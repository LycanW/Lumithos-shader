// Non-terrain shadow draws use assembled triangles to capture entity geometry and textures.
#define STAGE_VOXEL_GRID_WRITE
#include "/fx/lib/SceneGeo.glsl"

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

out vec2 gTexCoord;
out vec4 gColor;
flat out int gNeedTex;
flat out int gIsWater;

#ifdef ENTITY_REFLECTIONS_ENABLED
#define CAPTURE_ENTITY_TRIANGLES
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
bool captureEntityTexture(float area2, out vec2 uv[3], out uint texturePatch, out vec4 lightMoment, out bool hasCutout) {
    lightMoment = vec4(0.0);
    hasCutout = false;
    ivec2 sourceSize = textureSize(gtexture, 0);
    if (any(lessThanEqual(sourceSize, ivec2(0)))) return false;

    vec2 minPx = min(vTexCoord[0], min(vTexCoord[1], vTexCoord[2])) * vec2(sourceSize);
    vec2 maxPx = max(vTexCoord[0], max(vTexCoord[1], vTexCoord[2])) * vec2(sourceSize);
    ivec2 lo = clamp(ivec2(floor(minPx + 1e-3)), ivec2(0), sourceSize - 1);
    ivec2 hi = clamp(ivec2(ceil(maxPx - 1e-3)) - 1, lo, sourceSize - 1);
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
            if (!covered) hasCutout = true;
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
            ENTITY_TEXEL(offset + uint(x + y * size.x)) = packUnorm4x8(rgba);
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

bool registerEntityTriangle(ivec3 cell, uint slot, vec3 local0, vec3 e1, vec3 e2,
                            vec2 uv[3], vec3 tint, uint sky, uint texturePatch, uint pose, bool hasCutout) {
    uint localIndex = atomicAdd(primPool.entityPrimCount, 1u);
    uint entityBase = terrainPrimitiveCapacity();
    if (localIndex >= primitiveCapacity() - entityBase) return false;

    uint index = entityBase + localIndex;
    uint next = atomicExchange(ENTITY_HEAD(slot), index);
    ScenePrim prim = packScenePrim(local0, e1, e2, uv[0], uv[1], uv[2], tint, sky, false, false, next);
    if (hasCutout) prim.material.w |= 1u << PRIM_CUTOUT_BIT;
    #ifdef ENTITY_REFLECTION_HISTORY
        prim.traversal.z = pose; // This field holds the group traversal link on terrain.
    #endif
    prim.traversal.w = texturePatch;
    writeScenePrimitive(index, prim);

    // Record each occupied cell once for both traversal and next frame's clear.
    if (next == PRIM_END) {
        ENTITY_OCCUPIED_SLOT(localIndex) = slot;
        uint brick = voxelBrickIndex(cell >> 2);
        uint super = voxelNodeIndex(cell >> 4, SUPER_RES_XZ);
        atomicOr(ENTITY_BRICK_BITS(voxelOccupancyWord(brick)), voxelOccupancyMask(brick));
        atomicOr(ENTITY_SUPER_BITS(voxelOccupancyWord(super)), voxelOccupancyMask(super));
    }
    return true;
}

#include "/lib/SceneVoxelization.glsl"
#endif

void main() {
#ifdef ENTITY_REFLECTIONS_ENABLED
    #ifdef SHADOW_ENTITY_PROGRAM
        // Iris can batch parts of a model under a different renderStage.
        const bool isEntity = true;
    #else
        bool isEntity = renderStage == MC_RENDER_STAGE_ENTITIES;
    #endif
    vec3 lo, hi;
    if (isEntity && triangleOverlapsVoxelGrid(vVoxelPos[0], vVoxelPos[1], vVoxelPos[2], lo, hi)) {
        voxelizeTriangle(lo, hi, false, true, 0u);
    }
#endif

    vec2 cMin = min(gl_in[0].gl_Position.xy, min(gl_in[1].gl_Position.xy, gl_in[2].gl_Position.xy));
    vec2 cMax = max(gl_in[0].gl_Position.xy, max(gl_in[1].gl_Position.xy, gl_in[2].gl_Position.xy));
    if (cMax.x < -1.05 || cMin.x > 1.05 || cMax.y < -1.05 || cMin.y > 1.05) {
        return;
    }

    // Keep both front-facing and back-facing geometry in the shadow map (matching Iris's
    // double-sided shadow pass) so 1-block-thick walls, ceilings, stairs, slabs, and
    // corners are 100% airtight with zero light leaks.
    for (int i = 0; i < 3; ++i) {
        gl_Position = gl_in[i].gl_Position;
        gTexCoord   = vTexCoord[i];
        gColor      = vColor[i];
        gNeedTex    = 1;
        gIsWater    = 0;
        EmitVertex();
    }
    EndPrimitive();
}
