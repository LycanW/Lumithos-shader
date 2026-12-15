#ifndef LIB_RAYTRACE_GLSL
#define LIB_RAYTRACE_GLSL

#include "/lib/EmitterGeometry.glsl"

#ifdef TRACE_TERRAIN_GROUPS
#include "/lib/VoxelCellBounds.glsl"
#endif

#define VOXEL_TRACE_KEEP_HIT_SAMPLE
#include "/fx/lib/VoxelTraceHit.glsl"

float localLightWindow(float dist2, float strength) {
    float reach = clamp(strength * 16.0, 4.0, 16.0);
    float r2 = dist2 / (reach * reach);
    float window = max(1.0 - r2 * r2, 0.0);
    return window * window;
}

float emitterHorizonExtent(vec3 normal) {
    return 0.5 * dot(abs(normal), vec3(1.0));
}

float sampledEmitterShare(ivec3 voxel, vec3 receiver, vec3 normal, out uvec2 shape) {
    shape = uvec2(0u);
    if (!inVoxelBounds(voxel) || !inVoxelBounds(ivec3(floor(receiver)))) return 0.0;
    if (dot(vec3(voxel) + 0.5 - receiver, normal) + emitterHorizonExtent(normal) <= 0.0) return 0.0;

    uint slot = surfacePool.surfaces[voxelLinearIndex(voxel)].primHead >> 21u;
    if (slot == 0u || slot > LIGHT_CELL_CAP) return 0.0;
    ivec3 cell = voxel / 32;
    uint id = uint(cell.x + LIGHT_CELL_XZ * (cell.z + LIGHT_CELL_XZ * cell.y));
    uint index = lightList.cellLights[id * LIGHT_CELL_CAP + slot - 1u];
    shape = lightList.shapes[index];
    if ((shape.x & EMITTER_CUBE) != 0u) {
        shape.x = EMITTER_CUBE | frontEmitterFaces(shape.x, receiver - vec3(voxel));
    }
    if ((shape.x & ~EMITTER_CUBE) == 0u) return 0.0;

    vec4 lamp = lightList.lights[index].posAndPower;
    vec3 delta = lamp.xyz - receiver;
    return localLightWindow(dot(delta, delta), lamp.w);
}

bool directLightCovers(ivec3 voxel, vec3 receiver, vec3 normal) {
    uvec2 shape;
    return sampledEmitterShare(voxel, worldToVoxelPos(receiver), normal, shape) > 0.0;
}

float coveredHitEmission(TraceHit hit, vec3 receiver) {
    float emission = surfaceEmission(hit.pbrEmission, hit.blockEmission * hit.coverage, hit.f0, hit.albedo);
    #if EMITTER_RANGE > 0
        if (emission > 0.0 && beyondEmitterRange(hit.dist)) {
            vec3 faceNormal = hit.fromTrack2 ? vec3(0.0) : hit.normal;
            if (!emitterCoversCell(hit.voxel, faceNormal, worldToVoxelPos(receiver))) return 0.0;
        }
    #endif
    return emission;
}

vec3 indirectHitEmission(TraceHit hit, vec3 receiver, vec3 normal) {
    float emission = coveredHitEmission(hit, receiver);
    if (emission <= 0.0) return vec3(0.0);

    if (hit.blockEmission > 0.0 || (!hit.fromTrack2 && hit.pbrEmission > 0.0)) {
        uvec2 shape;
        float share = sampledEmitterShare(hit.voxel, worldToVoxelPos(receiver), normal, shape);
        if (share > 0.0) {
            bool cube = (shape.x & EMITTER_CUBE) != 0u;
            if (hit.fromTrack2 && !cube) {
                // The light table covers the primitive prefix searched by diffuse rays.
                vec3 local = worldToVoxelPos(hit.worldPos) - vec3(hit.voxel);
                if (inEmitterCell(local, hit.normal)) emission *= 1.0 - share;
            } else if (!hit.fromTrack2 && cube && (shape.x & (1u << normalToFaceIndex(hit.normal))) != 0u) {
                emission *= 1.0 - share;
            }
        }
    }
    return hit.albedo * (emission * EMISSIVE_SCALE);
}

#ifdef TRACE_TERRAIN_GROUPS
#define VOXEL_TRACE_CELL_BOUNDS(cell, slot) (cellHasTerrain(cell) ? voxelCellBounds.cells[slot] : uvec2(0u))
#endif
#ifdef LUMI_TRANSLUCENT_VGR_RECORD
#include "/fx/lib/TranslucentVoxelTrace.glsl"
#else
#define VOXEL_TRACE_FUNCTION traceScene
#include "/fx/lib/VoxelRayTraversal.glsl"
#undef VOXEL_TRACE_FUNCTION
#endif
#undef VOXEL_TRACE_KEEP_HIT_SAMPLE
#ifdef TRACE_TERRAIN_GROUPS
#undef VOXEL_TRACE_CELL_BOUNDS
#endif

TraceHit traceScene(vec3 worldOrigin, vec3 rayDir, int maxSteps, float atlasLod, bool passTranslucent) {
    return traceScene(worldOrigin, rayDir, maxSteps, atlasLod, passTranslucent, false);
}

TraceHit traceScene(vec3 worldOrigin, vec3 rayDir, int maxSteps, float atlasLod) {
    return traceScene(worldOrigin, rayDir, maxSteps, atlasLod, true);
}

// Fast 6-connected hierarchical shadow/visibility ray with stained-glass colored transmission.
// Trace the open segment to the sampled emitter surface, including blockers inside its voxel.
vec3 traceVisibility(vec3 vOrigin, vec3 rayDir, float distanceToLight) {
    ivec3 vCoord = ivec3(floor(vOrigin));
    // Exclude the sampled surface itself from the intersection tests at the ray endpoint.
    float targetDist = distanceToLight - max(2e-5, distanceToLight * 1.2e-6);

    vec3 safeDir = vec3(
        abs(rayDir.x) < 1e-6 ? (rayDir.x < 0.0 ? -1e-6 : 1e-6) : rayDir.x,
        abs(rayDir.y) < 1e-6 ? (rayDir.y < 0.0 ? -1e-6 : 1e-6) : rayDir.y,
        abs(rayDir.z) < 1e-6 ? (rayDir.z < 0.0 ? -1e-6 : 1e-6) : rayDir.z
    );
    vec3 invDir = 1.0 / safeDir;
    ivec3 stepSign = ivec3(greaterThan(safeDir, vec3(0.0))) * 2 - 1;
    ivec3 stepPos  = ivec3(greaterThan(safeDir, vec3(0.0)));
    ivec2 atlasTexSize = max(textureSize(colortex14, 0), ivec2(1));
    vec2  invAtlasSize = 1.0 / vec2(atlasTexSize);
    ivec3 enterFace = ivec3(
        stepSign.x > 0 ? 1 : 0,
        stepSign.y > 0 ? 3 : 2,
        stepSign.z > 0 ? 5 : 4
    );

    float tCur = 0.0;
    int lastAxis = -1;
    vec3 throughput = vec3(1.0);

    // Each iteration crosses at least one plane. A local light's proxy is at
    // most 16 blocks away, and its sampled surface lies in the proxy's cell.
    const int maxSteps = 34;
    for (int stepIdx = 0; stepIdx < maxSteps; ++stepIdx) {
        if (!inVoxelBounds(vCoord)) return vec3(0.0);
        if (tCur >= targetDist) return throughput;

        int shift = 0;
        if (texelFetch(superOccTex, vCoord >> 4, 0).r == 0u) {
            shift = 4;
        } else if (texelFetch(brickOccTex, vCoord >> 2, 0).r == 0u) {
            shift = 2;
        } else if (cellHasTerrain(texelFetch(voxelGridTex, vCoord, 0).r)) {
            uint slot = voxelLinearIndex(vCoord);
            SurfaceVoxel sv = readSurface(slot);

            if (lastAxis >= 0) {
                uint faceIdx = uint(enterFace[lastAxis]);
                uint faceDesc = sv.face[faceIdx];
                if (faceDesc == 0u && sv.primHead == PRIM_END) {
                    faceDesc = sv.face[faceIdx ^ 1u];
                    if (faceDesc == 0u) {
                        for (int k = 0; k < 6; ++k) {
                            if (sv.face[k] != 0u) { faceDesc = sv.face[k]; break; }
                        }
                    }
                }
                if (faceDesc != 0u) {
                    vec3 localHit = (vOrigin + rayDir * tCur) - vec3(vCoord);
                    bool isTinted, isTranslucent;
                    float blockEmit;
                    vec2 atlasUV = decodeFaceAtlasUV(faceDesc, faceIdx, localHit, invAtlasSize, isTinted, isTranslucent, blockEmit);
                    vec4 tex = textureLod(colortex14, atlasUV, 1.0);
                    if (tex.a >= 0.1) {
                        if (isTranslucent && blockEmit <= 0.0 && tex.a < 0.98) {
                            vec3 tintSrgb = isTinted ? unpackTint(sv.tintAndSky) : vec3(1.0);
                            throughput *= evalGlassTransmittance(tex.rgb * tintSrgb, tex.a);
                            if (maxOf(throughput) < 0.015) return vec3(0.0);
                        } else {
                            return vec3(0.0);
                        }
                    }
                }
            }

            uint primIdx = sv.primHead;
            if (primIdx != PRIM_END) {
                vec3 voxelExitPlane = (vec3(vCoord + stepPos) - vOrigin) * invDir;
                float tLimit = min(minOf(voxelExitPlane) + 1e-3, targetDist);
                float bestTransT = tLimit;
                vec3 localOrig = vOrigin - vec3(vCoord);
                bool hitTrans = false;
                vec3 transFilter = vec3(1.0);
                for (int guard = 0; guard < 48 && primIdx != PRIM_END; ++guard) {
                    uint curIdx = primIdx;
                    vec3 p0, e1, e2;
                    uvec2 traversal = PRIM_TRAVERSAL(curIdx).xy;
                    unpackScenePrimGeo(PRIM_GEO(curIdx), traversal.x, p0, e1, e2);
                    primIdx = traversal.y;

                    vec3 pvec = cross(rayDir, e2);
                    float det = dot(e1, pvec);
                    if (abs(det) < 1e-7) continue;
                    float invDet = 1.0 / det;

                    vec3 tvec = localOrig - p0;
                    float u = dot(tvec, pvec) * invDet;
                    bool reverseHalf = selectQuadHalf(traversal.x, localOrig, p0, e1, e2, pvec, invDet, tvec, u);
                    if (u < -1e-4 || u > 1.0001) continue;

                    vec3 qvec = cross(tvec, e1);
                    float v = dot(rayDir, qvec) * invDet;
                    if (v < -1e-4 || u + v > 1.0001) continue;
                    vec2 st = quadCoords(u, v, reverseHalf);
                    u = st.x; v = st.y;

                    float t = dot(e2, qvec) * invDet;
                    if (t <= 1e-4 || t < tCur - 1e-3 || t >= tLimit) continue;

                    vec2 uv0, uv1, uv2;
                    vec3 tintSrgb;
                    float primEmit;
                    bool primTrans, primWater;
                    unpackScenePrimShade(curIdx, uv0, uv1, uv2, tintSrgb, primEmit, primTrans, primWater);

                    vec2 hitUV = uv0 * (1.0 - u - v) + uv1 * u + uv2 * v;
                    vec4 tex = primWater ? vec4(1.0) : textureLod(colortex14, hitUV, 1.0);
                    if (!primWater && tex.a < 0.1) continue;

                    if (primWater || (primTrans && primEmit <= 0.0 && tex.a < 0.98)) {
                        if (t < bestTransT) {
                            hitTrans = true;
                            bestTransT = t;
                            transFilter = primWater ? exp(-waterExtinction(tintSrgb)) : evalGlassTransmittance(tex.rgb * tintSrgb, tex.a);
                        }
                    } else {
                        return vec3(0.0);
                    }
                }
                if (hitTrans) {
                    throughput *= transFilter;
                    if (maxOf(throughput) < 0.015) return vec3(0.0);
                }
            }
        }

        int nodeSize = 1 << shift;
        ivec3 nodeMin = (vCoord >> shift) << shift;
        ivec3 nodeExit = nodeMin + stepPos * nodeSize;
        vec3 tPlane = (vec3(nodeExit) - vOrigin) * invDir;

        float tNext;
        if (tPlane.x <= tPlane.y && tPlane.x <= tPlane.z) {
            tNext = tPlane.x;
            lastAxis = 0;
        } else if (tPlane.y <= tPlane.z) {
            tNext = tPlane.y;
            lastAxis = 1;
        } else {
            tNext = tPlane.z;
            lastAxis = 2;
        }

        tCur = max(tCur, tNext);
        if (tCur >= targetDist) return throughput;
        vec3 nextPos = vOrigin + rayDir * tCur;
        ivec3 nextCoord = clamp(ivec3(floor(nextPos)), nodeMin, nodeMin + ivec3(nodeSize - 1));
        nextCoord[lastAxis] = nodeExit[lastAxis] + (stepSign[lastAxis] < 0 ? -1 : 0);
        vCoord = nextCoord;
    }

    return vec3(0.0);
}

#endif
