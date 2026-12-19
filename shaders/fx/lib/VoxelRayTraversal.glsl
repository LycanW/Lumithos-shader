#ifdef TRACE_TERRAIN_GROUPS
#include "/fx/lib/VoxelTraceBounds.glsl"
#endif

// Instantiated by the shaderpack with a trace name and its voxel-cell bounds buffer.
#ifdef LUMI_VGR_RECORD_TRACE
VoxelHitRecord
#else
TraceHit
#endif
VOXEL_TRACE_FUNCTION(vec3 worldOrigin, vec3 rayDir, int maxSteps, float atlasLod, bool passTranslucent, bool includeEntities
#ifdef LUMI_VGR_TERRAIN_PROBE
                    , out bool needsEntityTrace
#endif
                    ) {
    // Face descriptors set bit 31. Triangle indices occupy the low 21 bits.
    const uint cubeHit = VGR_CUBE_HIT;
    #if defined(ENTITY_REFLECTIONS_ENABLED) && !defined(LUMI_VGR_TERRAIN_PROBE)
        const uint entityHit = VGR_ENTITY_HIT;
    #endif
    #ifdef LUMI_VGR_TERRAIN_PROBE
        needsEntityTrace = false;
    #endif
    vec3 throughput = vec3(1.0);

    vec3 vOrigin = worldToVoxelPos(worldOrigin);
    vec3 safeDir = voxelSafeDirection(rayDir);
    vec3 invDir = 1.0 / safeDir;
    ivec3 stepPos  = ivec3(greaterThan(safeDir, vec3(0.0)));
    ivec2 atlasTexSize = max(textureSize(colortex14, 0), ivec2(1));
    vec2  invAtlasSize = 1.0 / vec2(atlasTexSize);

    float tCur = 0.0;
    ivec3 vCoord = ivec3(floor(vOrigin));
    int entryFace = -1;

    if (!inVoxelBounds(vCoord)) {
        vec3 boxMax = vec3(VOXEL_RES_XZ, VOXEL_RES_Y, VOXEL_RES_XZ);
        vec3 t0 = (vec3(0.0) - vOrigin) * invDir;
        vec3 t1 = (boxMax - vOrigin) * invDir;
        vec3 tMinV = min(t0, t1);
        vec3 tMaxV = max(t0, t1);
        float tEnter = maxOf(tMinV);
        float tExit  = minOf(tMaxV);
        if (tExit < max(tEnter, 0.0)) {
            #ifdef LUMI_VGR_RECORD_TRACE
                return makeVoxelHitRecord(VGR_GRID_EXIT, 0u, 0.0, throughput);
            #else
            TraceHit miss = makeMissHit();
            miss.exitedGrid = true;
            return miss;
            #endif
        }
        tCur = max(tEnter, 0.0) + 1e-4;
        vCoord = ivec3(floor(vOrigin + safeDir * tCur));
        if (!inVoxelBounds(vCoord)) {
            #ifdef LUMI_VGR_RECORD_TRACE
                return makeVoxelHitRecord(VGR_GRID_EXIT, 0u, 0.0, throughput);
            #else
            TraceHit miss = makeMissHit();
            miss.exitedGrid = true;
            return miss;
            #endif
        }
        int entryAxis = (tMinV.x >= tMinV.y && tMinV.x >= tMinV.z) ? 0 : (tMinV.y >= tMinV.z ? 1 : 2);
        entryFace = entryAxis == 0 ? stepPos.x : (entryAxis == 1 ? 2 + stepPos.y : 4 + stepPos.z);
    }
    else if (isOpaqueTrack1Voxel(vCoord)) {
        #ifdef LUMI_VGR_RECORD_TRACE
        return makeVoxelHitRecord(VGR_INSIDE, 0u, 0.0, throughput);
        #else
        TraceHit result = makeMissHit();
        result.hit = true;
        result.dist = 0.0;
        result.worldPos = worldOrigin;
        result.normal = -safeDir;
        result.albedo = vec3(0.0);
        result.skyLight = 0.0;
        return result;
        #endif
    }

    for (int stepIdx = 0; stepIdx < maxSteps; ++stepIdx) {
        if (!inVoxelBounds(vCoord)) break;

        uint cell = texelFetch(voxelGridTex, vCoord, 0).r;
        #ifdef LUMI_VGR_TERRAIN_PROBE
            if ((cell & CELL_ENTITY) != 0u) {
                needsEntityTrace = true;
                #ifdef LUMI_VGR_RECORD_TRACE
                    return makeVoxelHitRecord(PRIM_END, 0u, 0.0, vec3(1.0));
                #else
                    return makeMissHit();
                #endif
            }
            // Retain the entity-aware occupancy hierarchy until the ray is proven clear.
            int shift = int((cell >> 5u) & 6u);
        #else
            int shift = int((cell >> (includeEntities ? 5u : 2u)) & 6u);
        #endif
        if (shift == 0) {
            uint slot = voxelLinearIndex(vCoord);
#if defined(ENTITY_REFLECTIONS_ENABLED) && !defined(LUMI_VGR_TERRAIN_PROBE)
            uint entityHead = includeEntities && (cell & CELL_ENTITY) != 0u ? ENTITY_HEAD(slot) : PRIM_END;
#else
            const uint entityHead = PRIM_END;
#endif
            if (cellHasTerrain(cell) || entityHead != PRIM_END) {
                SurfaceVoxel sv = readSurface(slot);

                vec3 voxelExitPlane = (vec3(vCoord + stepPos) - vOrigin) * invDir;
                float tVoxelExit = minOf(voxelExitPlane);
                float bestT = tVoxelExit + 1e-3;
                uint winner = PRIM_END;
                #if defined(VOXEL_TRACE_KEEP_HIT_SAMPLE) && !defined(LUMI_VGR_RECORD_TRACE)
                    // Immediate shading reuses the sample that passed the cutout test.
                    VoxelHitSample hitSample;
                #endif

                // --- Track 1: O(1) Full-Cube 6-Face Fast Path ---
                if (entryFace >= 0) {
                    uint faceIdx = uint(entryFace);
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
                        vec3 localHit = (vOrigin + safeDir * tCur) - vec3(vCoord);
                        bool isTinted, isTranslucent;
                        float blockEmit;
                        vec2 atlasUV = decodeFaceAtlasUV(faceDesc, faceIdx, localHit, invAtlasSize, isTinted, isTranslucent, blockEmit);
                        vec4 tex = textureLod(colortex14, atlasUV, atlasLod);
                        if (tex.a >= 0.1) {
                            vec3 tintSrgb = isTinted ? unpackTint(sv.tintAndSky) : vec3(1.0);
                            if (passTranslucent && isTranslucent && blockEmit <= 0.0 && tex.a < 0.98) {
                                throughput *= evalGlassTransmittance(tex.rgb * tintSrgb, tex.a);
                            } else {
                                bestT = tCur;
                                winner = faceDesc;
                                #if defined(VOXEL_TRACE_KEEP_HIT_SAMPLE) && !defined(LUMI_VGR_RECORD_TRACE)
                                    vec4 tintedTexel = vec4(tex.rgb * tintSrgb, isTranslucent ? tex.a : 1.0);
                                    hitSample = VoxelHitSample(vec3(0.0), atlasUV, tintedTexel, blockEmit);
                                #endif
                            }
                        }
                    }
                }

                // --- Track 2: Exact Non-Cube Primitives (Lazy Geometry Unpack and Pair Bounds) ---
                uint primIdx = sv.primHead;
                #ifdef TRACE_TERRAIN_GROUPS
                    if (primIdx != PRIM_END && rayMissesVoxelCellBounds(VOXEL_TRACE_CELL_BOUNDS(cell, slot), vOrigin - vec3(vCoord), invDir, bestT)) {
                        primIdx = PRIM_END;
                    }
                #endif
                uint nextEntity = winner != PRIM_END ? PRIM_END : entityHead;
                if (primIdx != PRIM_END || nextEntity != PRIM_END) {
                    vec3 localOrig = vOrigin - vec3(vCoord);
                    float bestTransT = bestT;
                    vec3 transFilter = vec3(1.0);
                    #ifdef TRACE_HIGH_PRIM_GUARD
                        const int maxPrims = TERRAIN_TRACE_MAX_PRIMITIVES;
                    #else
                        const int maxPrims = 48;
                    #endif
                    for (int guard = 0; ; ++guard) {
                        if (guard >= maxPrims || primIdx == PRIM_END) {
                            if (nextEntity == PRIM_END) break;
                            primIdx = nextEntity;
                            nextEntity = PRIM_END;
                            guard = 0;
                        }
                        uint curIdx = primIdx;
                        // The split layout keeps the next link and group bounds in one header.
                        #ifdef LUMI_OPAQUE_TERRAIN_TRACE
                            // Geometry and traversal data share one 32-byte record.
                            uvec4 geo = PRIM_GEO(curIdx);
                        #endif
                        uvec4 traversal = PRIM_TRAVERSAL(curIdx);
                        #if defined(ENTITY_REFLECTIONS_ENABLED) && !defined(LUMI_VGR_TERRAIN_PROBE)
                            bool entity = curIdx >= terrainPrimitiveCapacity();
                        #endif
#ifdef TRACE_TERRAIN_GROUPS
                        #ifdef LUMI_OPAQUE_TERRAIN_TRACE
                        bool hasPair = guard % TERRAIN_TRACE_GROUP_SIZE == 0;
                        const int partialGroupSize = maxPrims % TERRAIN_TRACE_GROUP_SIZE;
                        if (partialGroupSize != 0) hasPair = hasPair && guard < maxPrims - partialGroupSize;
                        #else
                        bool hasPair = guard % TERRAIN_TRACE_GROUP_SIZE == 0 && guard + TERRAIN_TRACE_GROUP_SIZE <= maxPrims;
                        #endif
                        #if defined(ENTITY_REFLECTIONS_ENABLED) && !defined(LUMI_VGR_TERRAIN_PROBE)
                            hasPair = hasPair && !entity;
                        #endif
                        if (hasPair) {
                            uvec2 group = traversal.zw;
                            uint link = group.x;
                            if ((link & 0x80000000u) != 0u) {
                                uint bounds = group.y;
                                uvec3 lo = uvec3(bounds, bounds >> 7u, bounds >> 14u) & 127u;
                                uvec3 hi = uvec3(bounds >> 21u, (bounds >> 28u) | ((link >> 21u) << 4u), link >> 24u) & 127u;
                                vec3 t0 = ((vec3(vCoord) + vec3(lo) * (1.0 / 31.0) - 2.002) - vOrigin) * invDir;
                                vec3 t1 = ((vec3(vCoord) + vec3(hi) * (1.0 / 31.0) - 1.998) - vOrigin) * invDir;
                                #ifdef LUMI_OPAQUE_TERRAIN_TRACE
                                float enter = max(maxOf(min(t0, t1)), 0.0);
                                float leave = min(minOf(max(t0, t1)), bestT + 0.002);
                                if (enter > leave) {
                                #else
                                float enter = maxOf(min(t0, t1)), leave = minOf(max(t0, t1));
                                if (leave < 0.0 || enter > bestT + 0.002 || enter > leave) {
                                #endif
                                    primIdx = link & PRIM_END;
                                    guard += TERRAIN_TRACE_GROUP_SIZE - 1;
                                    continue;
                                }
                            }
                        }
#endif
                        vec3 p0, e1, e2;
                        primIdx = traversal.y;
                        #ifdef LUMI_OPAQUE_TERRAIN_TRACE
                            unpackScenePrimGeo(geo, traversal.x, p0, e1, e2);
                        #else
                            unpackScenePrimGeo(PRIM_GEO(curIdx), traversal.x, p0, e1, e2);
                        #endif

                        vec3 pvec = cross(safeDir, e2);
                        float det = dot(e1, pvec);
                        if (abs(det) < 1e-7) continue;
                        float invDet = 1.0 / det;

                        vec3 tvec = localOrig - p0;
                        float u = dot(tvec, pvec) * invDet;
                        if (u < -1e-4 || u > 1.0001) continue;

                        vec3 qvec = cross(tvec, e1);
                        float v = dot(safeDir, qvec) * invDet;
                        if (v < -1e-4 || u + v > 1.0001) continue;

                        float t = dot(e2, qvec) * invDet;
                        if (t <= 1e-4) continue;
                        #if defined(ENTITY_REFLECTIONS_ENABLED) && !defined(LUMI_VGR_TERRAIN_PROBE)
                            if (entity && t < tCur - 1e-3) continue;
                            bool coplanarEntity = entity && (winner & (cubeHit | entityHit)) == entityHit && abs(t - bestT) <= 0.004;
                            if (!coplanarEntity && t >= bestT) continue;
                        #else
                            if (t >= bestT) continue;
                        #endif

                        #ifdef LUMI_TRANSLUCENT_VGR_RECORD
                            uvec4 packedShade = readScenePrimMaterial(curIdx);
                            uint material = packedShade.w;
                            bool primWater = ((material >> 29u) & 1u) != 0u;
                            if (passTranslucent && primWater) {
                                if (t < bestTransT) {
                                    bestTransT = t;
                                    transFilter = exp(-waterExtinction(unpackUnorm4x8(material).rgb));
                                }
                                continue;
                            }
                            vec2 hitUV = unpackUnorm2x16(packedShade.x) * (1.0 - u - v)
                                       + unpackUnorm2x16(packedShade.y) * u + unpackUnorm2x16(packedShade.z) * v;
                            bool primTrans = ((material >> 28u) & 1u) != 0u;
                            float primEmit = unpackScenePrimEmission(material);
                        #else
                        vec2 uv0, uv1, uv2;
                        vec3 tintSrgb;
                        float primEmit;
                        bool primTrans, primWater;
                        uint material = unpackScenePrimShade(curIdx, uv0, uv1, uv2, tintSrgb, primEmit, primTrans, primWater);

                        vec2 hitUV = uv0 * (1.0 - u - v) + uv1 * u + uv2 * v;
                        #endif
                        vec4 tex;
                        float alphaCutoff = 0.1;
                        #if defined(ENTITY_REFLECTIONS_ENABLED) && !defined(LUMI_VGR_TERRAIN_PROBE)
                            if (entity) {
                                tex = sampleEntityPatch(readScenePrimTexturePatch(curIdx), hitUV);
                                alphaCutoff = 0.5 / 255.0;
                            } else
                        #endif
                        tex = primWater ? vec4(1.0) : textureLod(colortex14, hitUV, atlasLod);
                        if (!primWater && tex.a < alphaCutoff) continue;

                        if (passTranslucent && (primWater || (primTrans && primEmit <= 0.0 && tex.a < 0.98))) {
                            if (t < bestTransT) {
                                bestTransT = t;
                                #ifdef LUMI_TRANSLUCENT_VGR_RECORD
                                    transFilter = evalGlassTransmittance(tex.rgb * unpackUnorm4x8(material).rgb, tex.a);
                                #else
                                    transFilter = primWater ? exp(-waterExtinction(tintSrgb)) : evalGlassTransmittance(tex.rgb * tintSrgb, tex.a);
                                #endif
                            }
                            continue;
                        }

                        #if defined(VOXEL_TRACE_KEEP_HIT_SAMPLE) && !defined(LUMI_VGR_RECORD_TRACE)
                            vec3 candidateNormal = cross(e1, e2);
                        #endif
                        #if defined(ENTITY_REFLECTIONS_ENABLED) && !defined(LUMI_VGR_TERRAIN_PROBE)
                            if (entity) {
                                // Deterministic coplanar entity layer priority (e.g. banner base cloth vs dye vs patterns):
                                // bit 2: front-facing (det > 0) > back-facing
                                // bit 1: cutout/decal overlay (patch has transparent texels) > solid base
                                // bit 0: tinted dye layer > untinted white base
                                bool frontFace = det > 0.0;
                                bool hasCutout = ((material >> 30u) & 1u) != 0u;
                                #ifdef LUMI_TRANSLUCENT_VGR_RECORD
                                    bool isTinted = minOf(unpackUnorm4x8(material).rgb) < 0.99;
                                #else
                                    bool isTinted = minOf(tintSrgb) < 0.99;
                                #endif
                                int entityPriority = (int(frontFace) << 2) | (int(hasCutout) << 1) | int(isTinted);
                                if (coplanarEntity) {
                                    #if defined(VOXEL_TRACE_KEEP_HIT_SAMPLE) && !defined(LUMI_VGR_RECORD_TRACE)
                                        vec3 candN = candidateNormal;
                                        vec3 prevN = hitSample.rawNormal;
                                    #else
                                        #ifdef LUMI_TRANSLUCENT_VGR_RECORD
                                            vec3 currentP0, currentE1, currentE2;
                                            uint currentNext;
                                            unpackScenePrimGeo(curIdx, currentP0, currentE1, currentE2, currentNext);
                                            vec3 candN = cross(currentE1, currentE2);
                                        #else
                                            vec3 candN = cross(e1, e2);
                                        #endif
                                        vec3 previousP0, previousE1, previousE2;
                                        uint previousNext;
                                        unpackScenePrimGeo(winner & PRIM_END, previousP0, previousE1, previousE2, previousNext);
                                        vec3 prevN = cross(previousE1, previousE2);
                                    #endif
                                    float nLen2 = dot(candN, candN) * dot(prevN, prevN);
                                    bool samePlane = nLen2 > 1e-12 && abs(dot(candN, prevN)) > 0.95 * sqrt(nLen2);
                                    if (samePlane) {
                                        int bestEntityPriority = int((winner >> 21u) & 7u);
                                        if (entityPriority < bestEntityPriority) continue;
                                        if (entityPriority == bestEntityPriority && curIdx <= (winner & PRIM_END)) continue;
                                    } else if (t >= bestT) {
                                        continue;
                                    }
                                }
                                winner = curIdx | (uint(entityPriority) << 21u) | entityHit;
                                bestT = coplanarEntity ? min(bestT, t) : t;
                            } else {
                                winner = curIdx;
                                bestT = t;
                            }
                        #else
                            winner = curIdx;
                            bestT = t;
                        #endif
                        #if defined(VOXEL_TRACE_KEEP_HIT_SAMPLE) && !defined(LUMI_VGR_RECORD_TRACE)
                            #if defined(ENTITY_REFLECTIONS_ENABLED) && !defined(LUMI_VGR_TERRAIN_PROBE)
                                if (!primTrans && !entity) tex.a = 1.0;
                            #else
                                if (!primTrans) tex.a = 1.0;
                            #endif
                            hitSample = VoxelHitSample(candidateNormal, hitUV, vec4(tex.rgb * tintSrgb, tex.a), primEmit);
                        #endif
                    }
                    if (bestTransT < bestT) {
                        throughput *= transFilter;
                    }
                }

                if (winner != PRIM_END) {
                    #ifdef LUMI_VGR_RECORD_TRACE
                    uint slotFace = slot;
                    if ((winner & cubeHit) != 0u) slotFace |= uint(entryFace) << 24u;
                    return makeVoxelHitRecord(winner, slotFace, bestT, throughput);
                    #else
                    uint faceIdx = (winner & cubeHit) != 0u ? uint(entryFace) : 0u;
                    #if defined(ENTITY_REFLECTIONS_ENABLED) && !defined(LUMI_VGR_TERRAIN_PROBE)
                        bool shadeEntities = includeEntities;
                    #else
                        const bool shadeEntities = false;
                    #endif
                    #ifdef VOXEL_TRACE_KEEP_HIT_SAMPLE
                        return finishVoxelSurfaceHit(winner, faceIdx, vCoord, sv.tintAndSky,
                                                     vOrigin, safeDir, bestT, throughput, hitSample, shadeEntities);
                    #else
                        return resolveVoxelSurfaceHit(winner, faceIdx, vCoord, sv.tintAndSky,
                                                      vOrigin, safeDir, bestT, throughput, atlasLod, invAtlasSize, shadeEntities);
                    #endif
                    #endif
                }
                if (maxOf(throughput) < 0.015) {
                    #ifdef LUMI_VGR_RECORD_TRACE
                    return makeVoxelHitRecord(PRIM_END, 0u, 0.0, vec3(0.0));
                    #else
                    TraceHit result = makeMissHit();
                    result.throughput = vec3(0.0);
                    return result;
                    #endif
                }
            }
        }

        int nodeSize = 1 << shift;
        ivec3 nodeMin = (vCoord >> shift) << shift;
        ivec3 nodeExit = nodeMin + stepPos * nodeSize;
        vec3 tPlane = (vec3(nodeExit) - vOrigin) * invDir;

        bool crossX = tPlane.x <= tPlane.y && tPlane.x <= tPlane.z;
        bool crossY = !crossX && tPlane.y <= tPlane.z;
        float tNext = crossX ? tPlane.x : (crossY ? tPlane.y : tPlane.z);
        entryFace = crossX ? stepPos.x : (crossY ? 2 + stepPos.y : 4 + stepPos.z);

        tCur = max(tCur, tNext);
        vec3 nextPos = vOrigin + safeDir * tCur;
        // Step outside only on the crossed axis. GLSL 4.30 lacks integer mix.
        vCoord = clamp(ivec3(floor(nextPos)), nodeMin, nodeMin + ivec3(nodeSize - 1));
        ivec3 outside = nodeExit + stepPos - 1;
        if (crossX) vCoord.x = outside.x;
        else if (crossY) vCoord.y = outside.y;
        else vCoord.z = outside.z;
    }

    #ifdef LUMI_VGR_RECORD_TRACE
    uint status = inVoxelBounds(vCoord) ? VGR_STEP_LIMIT : VGR_GRID_EXIT;
    return makeVoxelHitRecord(status, 0u, tCur, throughput);
    #else
    TraceHit result = makeMissHit();
    result.throughput = throughput;
    if (!inVoxelBounds(vCoord)) {
        result.exitedGrid = true;
    } else {
        result.worldPos = voxelToWorldPos(vOrigin + safeDir * tCur);
        result.dist = tCur;
    }
    return result;
    #endif
}
