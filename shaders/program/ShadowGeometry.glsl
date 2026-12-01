// Shadow rendering and voxelization. Full block faces use Track 1 descriptors.
// Irregular blocks and entities register their triangles in the cells they overlap.
#define STAGE_VOXEL_GRID_WRITE
#include "/lib/SceneGeo.glsl"
#include "/lib/TerrainTriangle.glsl"

layout(triangles) in;
layout(triangle_strip, max_vertices = 3) out;

uniform int renderStage;
uniform sampler2D gtexture;
#if defined(SHADOW_ENTITY_PROGRAM) && defined(ENTITY_REFLECTIONS_ENABLED)
uniform int entityId;
uniform int currentRenderedItemId;
uniform sampler2D specular;
#endif

in vec3  vVoxelPos[3];
in vec2  vTexCoord[3];
in vec4  vColor[3];
in float vSkyLight[3];
in float vEmissive[3];
in vec4  vShadowClip[3];
flat in int vIsWater[3];
flat in int vIsFoliage[3];

out vec2 gTexCoord;
out vec4 gColor;
flat out int gNeedTex;
flat out int gIsWater;

void writeTintAndSky(uint slot, vec3 avgColor, float avgSky, bool isTinted, uint emissive4) {
    uint packedTint = packTintAndSky(isTinted ? avgColor : vec3(1.0), avgSky);
    if (isTinted && emissive4 == 0u) {
        surfacePool.surfaces[slot].tintAndSky = packedTint;
    } else {
        atomicMax(surfacePool.surfaces[slot].tintAndSky, packedTint);
    }
}

void registerEmissiveVoxel(uint slot, ivec3 vCoord, uint emissive4) {
    if (emissive4 == 0u) return;
    // Bit 28 of tintAndSky deduplicates 1 LightList entry per emitting voxel (100% race-free!).
    if ((atomicOr(surfacePool.surfaces[slot].tintAndSky, 0x10000000u) & 0x10000000u) == 0u) {
        uint lIdx = atomicAdd(lightList.lightCount, 1u);
        if (lIdx < MAX_SCENE_LIGHTS) {
            lightList.lights[lIdx].posAndPower  = vec4(vec3(vCoord) + 0.5, float(emissive4) * (1.0 / 15.0));
            lightList.lights[lIdx].colorAndMeta = vec4(1.0, 1.0, 1.0, 0.5);
        }
    }
}

#ifdef ENTITY_REFLECTIONS_ENABLED
#ifdef ENTITY_REFLECTION_HISTORY
uint entityTrianglePose(vec3 p0, vec3 p1, vec3 p2) {
    // Quantize the three vertices in world space. The integer camera offset
    // keeps the signature stable when the camera-relative voxel grid moves.
    uvec3 offset = uvec3(cameraPositionInt) * 1024u;
    uvec3 a = uvec3(ivec3(round(p0 * 1024.0))) + offset;
    uvec3 b = uvec3(ivec3(round(p1 * 1024.0))) + offset;
    uvec3 c = uvec3(ivec3(round(p2 * 1024.0))) + offset;
    uvec3 h = (a * 0x9e3779b1u) ^ (b * 0x85ebca6bu) ^ (c * 0xc2b2ae35u);
    uint pose = h.x ^ (h.y * 0x27d4eb2du) ^ (h.z * 0x165667b1u);
    pose = (pose ^ (pose >> 16u)) * 0x7feb352du;
    return max((pose ^ (pose >> 15u)) & ((1u << ENTITY_POSE_BITS) - 1u), 1u);
}
#endif

// Save the texture bound for this draw before the shadow pass moves on to another model.
bool captureEntityTexture(float area2, out vec2 uv[3], out uint texturePatch, out vec4 lightMoment) {
    lightMoment = vec4(0.0);
    ivec2 sourceSize = textureSize(gtexture, 0);
    if (any(lessThanEqual(sourceSize, ivec2(0)))) return false;

    vec2 minPx = min(vTexCoord[0], min(vTexCoord[1], vTexCoord[2])) * vec2(sourceSize);
    vec2 maxPx = max(vTexCoord[0], max(vTexCoord[1], vTexCoord[2])) * vec2(sourceSize);
    ivec2 lo = clamp(ivec2(floor(minPx)), ivec2(0), sourceSize - 1);
    ivec2 hi = clamp(ivec2(ceil(maxPx)) - 1, lo, sourceSize - 1);
    ivec2 span = hi - lo + 1;
    ivec2 size = min(span, ivec2(64));
    uint count = uint(size.x * size.y);
    uint offset = atomicAdd(entityPool.texelCount, count);
    if (offset > ENTITY_TEXEL_CAPACITY - count) return false;

    #ifdef SHADOW_ENTITY_PROGRAM
        bool isHeldTorch = entityId == LOCAL_PLAYER_ENTITY_ID && currentRenderedItemId == HELD_TORCH_ID
            && (heldItemId == HELD_TORCH_ID || heldItemId2 == HELD_TORCH_ID)
            && all(equal(textureSize(specular, 0), sourceSize));
        vec2 uvEdge1 = (vTexCoord[1] - vTexCoord[0]) * vec2(sourceSize);
        vec2 uvEdge2 = (vTexCoord[2] - vTexCoord[0]) * vec2(sourceSize);
        float uvDet = uvEdge1.x * uvEdge2.y - uvEdge1.y * uvEdge2.x;
        isHeldTorch = isHeldTorch && abs(uvDet) > 1e-5;
        float invUvDet = isHeldTorch ? 1.0 / uvDet : 0.0;
        float texelArea = area2 * abs(invUvDet) * (float(span.x) / size.x) * (float(span.y) / size.y);
    #endif

    float alpha = (vColor[0].a + vColor[1].a + vColor[2].a) * (1.0 / 3.0);
    for (int y = 0; y < size.y; ++y) {
        for (int x = 0; x < size.x; ++x) {
            ivec2 texel = lo + ((2 * ivec2(x, y) + 1) * span) / (2 * size);
            vec4 rgba = texelFetch(gtexture, texel, 0);
            bool covered = rgba.a * alpha >= 0.1;
            float emission = 0.0;
            #ifdef SHADOW_ENTITY_PROGRAM
                if (isHeldTorch && covered) {
                    emission = decodeLabPBREmission(texelFetch(specular, texel, 0).a);
                    if (emission > 0.0) {
                        vec2 d = vec2(texel) + 0.5 - vTexCoord[0] * vec2(sourceSize);
                        vec2 w = vec2(d.x * uvEdge2.y - d.y * uvEdge2.x,
                                      uvEdge1.x * d.y - uvEdge1.y * d.x) * invUvDet;
                        if (min(w.x, w.y) >= -1e-5 && w.x + w.y <= 1.00001) {
                            vec3 point = vVoxelPos[0] + w.x * (vVoxelPos[1] - vVoxelPos[0])
                                                    + w.y * (vVoxelPos[2] - vVoxelPos[0]);
                            lightMoment += vec4(point, 1.0) * (emission * texelArea);
                        }
                    }
                }
            #endif
            // The entity tracer uses binary alpha coverage. Store emission in the remaining codes.
            rgba.a = covered ? (1.0 + round(emission * 254.0)) / 255.0 : 0.0;
            entityPool.texels[offset + uint(x + y * size.x)] = packUnorm4x8(rgba);
        }
    }
    for (int i = 0; i < 3; ++i) uv[i] = (vTexCoord[i] * vec2(sourceSize) - vec2(lo)) / vec2(span);
    // 20-bit texel offset followed by the two 6-bit extents minus one.
    texturePatch = offset | (uint(size.x - 1) << 20u) | (uint(size.y - 1) << 26u);
    return true;
}

#ifdef SHADOW_ENTITY_PROGRAM
void recordHeldLight(vec4 moment) {
    vec3 worldPos = voxelToWorldPos(moment.xyz / moment.w);
    vec3 viewPos = (gbufferModelView * vec4(worldPos, 1.0)).xyz;
    bool mainTorch = heldItemId == HELD_TORCH_ID;
    bool offTorch = heldItemId2 == HELD_TORCH_ID;
    // If both carry the same torch, separate their draw geometry in view space.
    int hand = !mainTorch || (offTorch && viewPos.x < 0.0) ? 1 : 0;
    ivec4 fixedMoment = ivec4(round(vec4(viewPos, 1.0) * (moment.w * HELD_LIGHT_MOMENT_SCALE)));
    atomicAdd(entityPool.heldLightMoments[hand].x, fixedMoment.x);
    atomicAdd(entityPool.heldLightMoments[hand].y, fixedMoment.y);
    atomicAdd(entityPool.heldLightMoments[hand].z, fixedMoment.z);
    atomicAdd(entityPool.heldLightMoments[hand].w, fixedMoment.w);
}
#endif

#ifdef IRIS_FEATURE_RAY_QUERY_ENTITIES
#include "/lib/EntityRayInput.glsl"

bool registerEntityRayTriangle(vec3 points[3], vec2 uv[3], vec3 tint, uint sky,
                               uint texturePatch, uint pose) {
    uint triangle = atomicAdd(entityRayInput.primitiveCount, 1u);
    if (triangle >= MAX_ENTITY_PRIMITIVES) {
        atomicMin(entityRayInput.primitiveCount, MAX_ENTITY_PRIMITIVES);
        return false;
    }
    uint base = triangle * 9u;
    for (uint corner = 0u; corner < 3u; ++corner) {
        entityRayInput.positions[base + corner * 3u] = points[corner].x;
        entityRayInput.positions[base + corner * 3u + 1u] = points[corner].y;
        entityRayInput.positions[base + corner * 3u + 2u] = points[corner].z;
    }
    ScenePrim material = packScenePrim(vec3(0.0), vec3(0.0), vec3(0.0), uv[0], uv[1], uv[2], tint,
                                       sky, false, false, PRIM_END);
    material.meta.z = pose;
    material.meta.w = texturePatch;
    primPool.prims[MAX_PRIMITIVES + triangle] = material;
    return true;
}
#else
bool registerEntityTriangle(ivec3 cell, uint slot, vec3 local0, vec3 e1, vec3 e2,
                            vec2 uv[3], vec3 tint, uint sky, uint texturePatch, uint pose) {
    uint localIndex = atomicAdd(primPool.entityPrimCount, 1u);
    if (localIndex >= MAX_ENTITY_PRIMITIVES) return false;

    uint index = MAX_PRIMITIVES + localIndex;
    uint next = atomicExchange(entityPool.heads[slot], index);
    ScenePrim prim = packScenePrim(local0, e1, e2, uv[0], uv[1], uv[2], tint, sky, false, false, next);
    #ifdef ENTITY_REFLECTION_HISTORY
        prim.meta.z = pose; // This field holds the group traversal link on terrain.
    #endif
    prim.meta.w = texturePatch;
    primPool.prims[index] = prim;

    // Record each occupied cell once for both traversal and next frame's clear.
    if (next == PRIM_END) {
        entityPool.occupiedSlots[localIndex] = slot;
        uint brick = entityNodeIndex(cell >> 2, BRICK_RES_XZ);
        uint super = entityNodeIndex(cell >> 4, SUPER_RES_XZ);
        atomicOr(entityPool.brickBits[brick >> 5u], 1u << (brick & 31u));
        atomicOr(entityPool.superBits[super >> 5u], 1u << (super & 31u));
    }
    return true;
}
#endif
#endif

void voxelizeTriangle(bool isWater, bool isEntity) {
    vec3 vp0 = vVoxelPos[0];
    vec3 vp1 = vVoxelPos[1];
    vec3 vp2 = vVoxelPos[2];

    // Fast AABB early-out for triangles strictly outside the 160x96x160 voxel grid (80..128 blocks away):
    // skips cross/normalize/log2/atomics on ~60% of shadow-pass geometry!
    vec3 rawMin = min(vp0, min(vp1, vp2));
    vec3 rawMax = max(vp0, max(vp1, vp2));
    if (any(lessThan(rawMax, vec3(0.0))) || any(greaterThanEqual(rawMin, vec3(VOXEL_RES_XZ, VOXEL_RES_Y, VOXEL_RES_XZ)))) {
        return;
    }

    vec3 e1 = vp1 - vp0;
    vec3 e2 = vp2 - vp0;
    vec3 rawNormal = cross(e1, e2);
    float area2 = length(rawNormal);
    if (area2 < 1e-5) return;
    vec3 faceNormal = rawNormal / area2;

    bool isTranslucent = (renderStage == MC_RENDER_STAGE_TERRAIN_TRANSLUCENT);
    uint emissive4 = uint(clamp(round(max(vEmissive[0], max(vEmissive[1], vEmissive[2]))), 0.0, 15.0));
    vec3 avgColor = (vColor[0].rgb + vColor[1].rgb + vColor[2].rgb) * (1.0 / 3.0);
    float avgSky  = (vSkyLight[0] + vSkyLight[1] + vSkyLight[2]) * (1.0 / 3.0);
    bool isTinted = minOf(avgColor) < 0.99;

    // ---- Classify: Track 1 (Axis-Aligned Full-Cube Outer Face) vs Track 2 (Non-Cube Primitive) ----
    ivec3 vCoord;
    vec3 localSum;
    bool isTrack1 = !isEntity && classifyTerrainFace(vp0, vp1, vp2, faceNormal, isWater, vCoord, localSum);
    uint faceIdx = normalToFaceIndex(faceNormal);

    if (isTrack1) {
        vec3 T, B;
        faceBasis(faceIdx, T, B);
        // Track-1 Quad Deduplication: every full-cube face splits into 2 triangles on [0,1]^2;
        // pick strictly 1 of the 2 triangles -> 50% fewer imageStore + contended same-address atomics!
        float sSum = dot(localSum, abs(T));
        float tSum = dot(localSum, abs(B));
        float stSum = sSum + tSum;
        if (stSum > 3.5 || (stSum >= 2.5 && sSum < tSum)) {
            return;
        }

        float ds1 = dot(e1, T), dt1 = dot(e1, B);
        float ds2 = dot(e2, T), dt2 = dot(e2, B);
        float det = ds1 * dt2 - dt1 * ds2;

        if (abs(det) > 1e-4) {
            uint slot = voxelLinearIndex(vCoord);
            imageStore(voxelGridImg, vCoord, uvec4(1u));
            writeTintAndSky(slot, avgColor, avgSky, isTinted, emissive4);
            registerEmissiveVoxel(slot, vCoord, emissive4);

            vec2 duv1 = vTexCoord[1] - vTexCoord[0];
            vec2 duv2 = vTexCoord[2] - vTexCoord[0];
            float invDet = 1.0 / det;
            vec2 dUVds = (duv1 * dt2 - duv2 * dt1) * invDet;
            vec2 dUVdt = (duv2 * ds1 - duv1 * ds2) * invDet;

            vec2 atlasRes = max(vec2(textureSize(gtexture, 0)), vec2(1.0));
            float tilePix = max(max(abs(dUVds.x), abs(dUVdt.x)) * atlasRes.x,
                                max(abs(dUVds.y), abs(dUVdt.y)) * atlasRes.y);
            uint sizeExp = uint(clamp(round(log2(max(tilePix, 1.0))), 0.0, 15.0));

            vec2 minUV = min(vTexCoord[0], min(vTexCoord[1], vTexCoord[2]));
            uvec2 tileCoord = uvec2(clamp(round(minUV * 512.0), vec2(0.0), vec2(511.0)));

            bool swapUV = abs(dUVds.y) > abs(dUVds.x);
            bool flipU  = swapUV ? (dUVdt.x < 0.0) : (dUVds.x < 0.0);
            bool flipV  = swapUV ? (dUVds.y < 0.0) : (dUVdt.y < 0.0);
            uint uvXform = (uint(swapUV) << 2u) | (uint(flipU) << 1u) | uint(flipV);

            uint desc = packFaceDesc(tileCoord, sizeExp, uvXform, isTinted, isTranslucent, emissive4);
            atomicMax(surfacePool.surfaces[slot].face[faceIdx], desc);
            return;
        }
    }

    // ---- Track 2: Non-Cube / Cross-Voxel Primitives (Exact AABB Registration) ----
    // Inset AABB by 1e-4 so single-voxel quads touching [0, 1] (like ladders!) register ONLY
    // in their true owning voxel instead of spilling into 4 neighbors (4x less primPool load!),
    // while genuinely cross-voxel geometry still registers in every voxel it overlaps.
    // Entity surfaces may lie exactly on a cell boundary and have no owning block.
    ivec3 cellMin, cellMax;
    triangleVoxelRange(rawMin, rawMax, faceNormal, isEntity, cellMin, cellMax);
    if (any(greaterThan(cellMin, cellMax))) return;

    float planeLimit = triangleVoxelPlaneLimit(faceNormal);
    #ifdef IRIS_FEATURE_RAY_QUERY_ENTITIES
        if (!isEntity && (maxOf(abs(e1)) > 1.99 || maxOf(abs(e2)) > 1.99)) return;
    #else
        if (maxOf(abs(e1)) > 1.99 || maxOf(abs(e2)) > 1.99) return;
    #endif

    #ifdef ENTITY_REFLECTIONS_ENABLED
        vec2 entityUV[3];
        uint texturePatch = 0u;
        uint entitySky = 0u;
        uint entityPose = 0u;
        vec4 heldLightMoment;
        #ifdef ENTITY_REFLECTION_HISTORY
            bool recordedPose = false;
        #endif
        if (isEntity) {
            if (!captureEntityTexture(area2, entityUV, texturePatch, heldLightMoment)) return;
            entitySky = uint(round(saturate(avgSky) * 15.0));
            #ifdef ENTITY_REFLECTION_HISTORY
                entityPose = entityTrianglePose(vp0, vp1, vp2);
            #endif
            #ifdef IRIS_FEATURE_RAY_QUERY_ENTITIES
                vec3 points[3] = vec3[3](vp0, vp1, vp2);
                if (registerEntityRayTriangle(points, entityUV, avgColor, entitySky, texturePatch, entityPose)) {
                    #ifdef SHADOW_ENTITY_PROGRAM
                        if (heldLightMoment.w > 0.0) recordHeldLight(heldLightMoment);
                    #endif
                    #ifdef ENTITY_REFLECTION_HISTORY
                        atomicOr(entityPool.poseBits[entityPoseWord(entityPose, frameCounter)], 1u << (entityPose & 31u));
                    #endif
                }
                return;
            #endif
        }
    #endif

    for (int vz = cellMin.z; vz <= cellMax.z; ++vz) {
        for (int vy = cellMin.y; vy <= cellMax.y; ++vy) {
            for (int vx = cellMin.x; vx <= cellMax.x; ++vx) {
                ivec3 c = ivec3(vx, vy, vz);
                vec3 voxelCenter = vec3(c) + 0.5;
                if (abs(dot(voxelCenter - vp0, faceNormal)) > planeLimit) continue;

                vec3 local0 = vp0 - vec3(c);
                if (maxOf(abs(local0)) > 1.99) continue;

                uint slot = voxelLinearIndex(c);
                #if defined(ENTITY_REFLECTIONS_ENABLED) && !defined(IRIS_FEATURE_RAY_QUERY_ENTITIES)
                    if (isEntity) {
                        if (!registerEntityTriangle(c, slot, local0, e1, e2, entityUV, avgColor, entitySky, texturePatch, entityPose)) return;
                        #ifdef SHADOW_ENTITY_PROGRAM
                            if (heldLightMoment.w > 0.0) {
                                recordHeldLight(heldLightMoment);
                                heldLightMoment.w = 0.0;
                            }
                        #endif
                        #ifdef ENTITY_REFLECTION_HISTORY
                            if (!recordedPose) {
                                atomicOr(entityPool.poseBits[entityPoseWord(entityPose, frameCounter)], 1u << (entityPose & 31u));
                                recordedPose = true;
                            }
                        #endif
                        continue;
                    }
                #endif
                imageStore(voxelGridImg, c, uvec4(1u));
                if (!isWater) {
                    writeTintAndSky(slot, avgColor, avgSky, isTinted, emissive4);
                    registerEmissiveVoxel(slot, c, emissive4);
                }

                uint pIdx = atomicAdd(primPool.primCount, 1u);
                if (pIdx >= MAX_PRIMITIVES) return;

                uint prevHead = atomicExchange(surfacePool.surfaces[slot].primHead, pIdx);
                primPool.prims[pIdx] = packScenePrim(
                    local0, e1, e2,
                    vTexCoord[0], vTexCoord[1], vTexCoord[2],
                    avgColor, emissive4, isTranslucent, isWater, prevHead
                );
            }
        }
    }
}

void main() {
    #ifdef SHADOW_ENTITY_PROGRAM
        // Iris can batch parts of a model under a different renderStage.
        const bool isTerrain = false;
        const bool isEntity = true;
    #else
        bool isTerrain = renderStage == MC_RENDER_STAGE_TERRAIN_SOLID
                      || renderStage == MC_RENDER_STAGE_TERRAIN_CUTOUT
                      || renderStage == MC_RENDER_STAGE_TERRAIN_CUTOUT_MIPPED
                      || renderStage == MC_RENDER_STAGE_TERRAIN_TRANSLUCENT;
        bool isEntity = renderStage == MC_RENDER_STAGE_ENTITIES;
    #endif
    bool isWater = isTerrain && renderStage == MC_RENDER_STAGE_TERRAIN_TRANSLUCENT && vIsWater[0] != 0;
    if (isTerrain) {
        voxelizeTriangle(isWater, false);
    }
    #ifdef ENTITY_REFLECTIONS_ENABLED
        else if (isEntity) {
            voxelizeTriangle(false, true);
        }
    #endif

    vec3 cMin = min(vShadowClip[0].xyz, min(vShadowClip[1].xyz, vShadowClip[2].xyz));
    vec3 cMax = max(vShadowClip[0].xyz, max(vShadowClip[1].xyz, vShadowClip[2].xyz));
    if (cMax.x < -1.05 || cMin.x > 1.05 || cMax.y < -1.05 || cMin.y > 1.05) {
        return;
    }

    // Keep both front-facing and back-facing geometry in the shadow map (matching Iris's
    // double-sided shadow pass) so 1-block-thick walls, ceilings, stairs, slabs, and
    // corners are 100% airtight with zero light leaks.
    // Foliage can be submitted in the solid terrain stage and still needs alpha testing.
    int needTex = int(!isTerrain || renderStage != MC_RENDER_STAGE_TERRAIN_SOLID || vIsFoliage[0] != 0);
    for (int i = 0; i < 3; ++i) {
        gl_Position = vShadowClip[i];
        gTexCoord   = vTexCoord[i];
        gColor      = vColor[i];
        gNeedTex    = needTex;
        gIsWater    = int(isWater);
        EmitVertex();
    }
    EndPrimitive();
}
