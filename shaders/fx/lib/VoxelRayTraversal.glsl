#ifdef TRACE_TERRAIN_GROUPS
#include "/fx/lib/VoxelTraceBounds.glsl"
#endif

// One traversal, specialized at compile time for finite visibility, hit records or shading.
#if defined(ENTITY_REFLECTIONS_ENABLED) && defined(VOXEL_TRACE_ALLOW_ENTITIES) && !defined(LUMI_VGR_TERRAIN_PROBE) && !defined(VOXEL_TRACE_VISIBILITY)
#define VOXEL_TRACE_ENTITIES
#endif
#ifdef VOXEL_TRACE_VISIBILITY
vec3 VOXEL_TRACE_FUNCTION(vec3 vOrigin, vec3 rayDir, float targetDist, int maxSteps, float atlasLod, uint targetPrimitive) {
    const bool passTranslucent = true;
#else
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
    #ifdef VOXEL_TRACE_ENTITIES
        const uint entityHit = VGR_ENTITY_HIT;
    #endif
    #ifdef LUMI_VGR_TERRAIN_PROBE
        needsEntityTrace = false;
    #endif
    vec3 vOrigin = worldToVoxelPos(worldOrigin);
#endif
    vec3 throughput = vec3(1.0);
    vec3 safeDir = voxelSafeDirection(rayDir);
    // Keep the sampled light segment exact. Only its DDA reciprocal needs a safe direction.
    #ifdef VOXEL_TRACE_VISIBILITY
        vec3 traceDir = rayDir;
    #else
        vec3 traceDir = safeDir;
    #endif
    vec3 invDir = 1.0 / safeDir;
    ivec3 stepPos  = ivec3(greaterThan(safeDir, vec3(0.0)));
    ivec2 atlasTexSize = sceneAtlasSize();
    vec2  invAtlasSize = 1.0 / vec2(atlasTexSize);

    float tCur = 0.0;
    ivec3 vCoord = ivec3(floor(vOrigin));
    int entryFace = -1;

    #ifdef VOXEL_TRACE_VISIBILITY
    if (!inVoxelBounds(vCoord)) return vec3(0.0);
    if (targetDist <= 0.0) return throughput;
    #else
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
    #endif

    // Empty space can span several bricks. Regroup at the next occupied
    // voxel; both loops together consume exactly one visit per grid load.
    int stepIdx = 0;
    for (;;) {
        uint cell = 0u;
        while (stepIdx < maxSteps && inVoxelBounds(vCoord)) {
            cell = texelFetch(voxelGridTex, vCoord, 0).r;
            ++stepIdx;
            if ((cell & (CELL_TERRAIN | CELL_ENTITY)) != 0u) break;
            advanceVoxelRay(vOrigin, traceDir, invDir, stepPos, cell, vCoord, tCur, entryFace);
            #ifdef VOXEL_TRACE_VISIBILITY
                if (tCur >= targetDist) return throughput;
            #endif
        }
        #ifndef VOXEL_TRACE_VISIBILITY
        // An entering ray has a face, including when it started outside the
        // grid. Only the true origin can be inside a solid. Reuse its load.
        if (entryFace < 0 && (isOpaqueCubeDescriptor(cell) ||
                              (maxSteps <= 0 && isOpaqueTrack1Voxel(vCoord)))) {
            #ifdef LUMI_VGR_RECORD_TRACE
                return makeVoxelHitRecord(VGR_INSIDE, 0u, 0.0, throughput);
            #else
                TraceHit result = makeMissHit();
                result.hit = true;
                result.dist = 0.0;
                result.worldPos = worldOrigin;
                result.normal = -safeDir;
                result.skyLight = 0.0;
                return result;
            #endif
        }
        #endif
        if ((cell & (CELL_TERRAIN | CELL_ENTITY)) == 0u) break;
        #ifdef LUMI_VGR_TERRAIN_PROBE
            if ((cell & CELL_ENTITY) != 0u) {
                needsEntityTrace = true;
                #ifdef LUMI_VGR_RECORD_TRACE
                    return makeVoxelHitRecord(PRIM_END, 0u, 0.0, vec3(1.0));
                #else
                    return makeMissHit();
                #endif
            }
        #endif
        vec3 voxelExitPlane = (vec3(vCoord + stepPos) - vOrigin) * invDir;
        {
            uint slot = voxelLinearIndex(vCoord);
#ifdef VOXEL_TRACE_ENTITIES
            uint entityHead = includeEntities && (cell & CELL_ENTITY) != 0u ? ENTITY_HEAD(slot) : PRIM_END;
#else
            const uint entityHead = PRIM_END;
#endif
            if (cellHasTerrain(cell) || entityHead != PRIM_END) {
                #ifdef TRACE_TERRAIN_GROUPS
                    uvec2 cellBounds = VOXEL_TRACE_CELL_BOUNDS(cell, slot);
                    bool commonFace = (cell & CELL_UNIFORM_CUBE) != 0u;
                    uint svPrimHead = commonFace ? PRIM_END : (cellBounds.x & PRIM_END);
                #else
                    const bool commonFace = false;
                    const uvec2 cellBounds = uvec2(0u);
                    uint svPrimHead = surfacePool.surfaces[slot].primHead & PRIM_END;
                #endif
                uint svTintAndSky = 0u;
                bool loadedTint = false;

                float tVoxelExit = minOf(voxelExitPlane);
                float bestT = tVoxelExit + 1e-3;
                #ifdef VOXEL_TRACE_VISIBILITY
                    bestT = min(bestT, targetDist);
                #endif
                uint winner = PRIM_END;
                #if defined(VOXEL_TRACE_KEEP_HIT_SAMPLE) && !defined(LUMI_VGR_RECORD_TRACE)
                    // Immediate shading reuses the sample that passed the cutout test.
                    VoxelHitSample hitSample;
                #endif

                // --- Track 1: O(1) Full-Cube 6-Face Fast Path ---
                if (entryFace >= 0 && (cell & CELL_FACES) != 0u) {
                    uint faceIdx = uint(entryFace);
                    // Pure cubes may use the opposite face, then the first
                    // present face. Mixed cells only use the actual entry.
                    uint faceDesc = cellBounds.x;
                    if (!commonFace) {
                        uint mask = (cell & CELL_FACES) >> CELL_FACE_SHIFT;
                        uint sourceFace = faceIdx;
                        if (svPrimHead == PRIM_END && (mask & (1u << faceIdx)) == 0u) {
                            uint opposite = faceIdx ^ 1u;
                            sourceFace = (mask & (1u << opposite)) != 0u ? opposite : uint(findLSB(mask));
                        }
                        faceDesc = surfacePool.surfaces[slot].face[sourceFace];
                    }
                    if (faceDesc != 0u) {
                        vec3 localHit = (vOrigin + traceDir * tCur) - vec3(vCoord);
                        bool isTinted, isTranslucent;
                        float blockEmit;
                        vec2 atlasUV = decodeFaceAtlasUV(faceDesc, faceIdx, localHit, invAtlasSize, isTinted, isTranslucent, blockEmit);
                        vec4 tex = textureLod(lumiBlockAtlas, atlasUV, atlasLod);
                        if (tex.a >= 0.1) {
                            svTintAndSky = commonFace ? cellBounds.y : surfacePool.surfaces[slot].tintAndSky;
                            loadedTint = true;
                            vec3 tintSrgb = unpackFaceTint(svTintAndSky, isTinted);
                            if (passTranslucent && isTranslucent && blockEmit <= 0.0 && tex.a < 0.98) {
                                throughput *= evalGlassTransmittance(tex.rgb * tintSrgb, tex.a);
                                #ifdef VOXEL_TRACE_VISIBILITY
                                    if (maxOf(throughput) < 0.015) return vec3(0.0);
                                #endif
                            } else {
                                #ifdef VOXEL_TRACE_VISIBILITY
                                    return vec3(0.0);
                                #else
                                    bestT = tCur;
                                    winner = faceDesc;
                                #if defined(VOXEL_TRACE_KEEP_HIT_SAMPLE) && !defined(LUMI_VGR_RECORD_TRACE)
                                    vec4 tintedTexel = vec4(tex.rgb * tintSrgb, isTranslucent ? tex.a : 1.0);
                                    hitSample = VoxelHitSample(vec3(0.0), atlasUV, tintedTexel, blockEmit);
                                #endif
                                #endif
                            }
                        }
                    }
                }

                // --- Track 2: shortlist in capture order, then exact intersection ---
                uint primIdx = svPrimHead;
                vec3 localOrig = vOrigin - vec3(vCoord);
                #ifdef TRACK2_PACKET_BOUNDS
                    bool usePackets = (cell & CELL_PACKETS) != 0u;
                    PacketQuery query;
                    uint candidates = 0u, nextPacket = PRIM_END;
                #endif
                #ifdef TRACE_TERRAIN_GROUPS
                    if (primIdx != PRIM_END) {
                        vec2 interval = voxelBoundsInterval(cellBounds, vec3(0.0), localOrig, invDir, bestT);
                        if (interval.x > interval.y) primIdx = PRIM_END;
                        #ifdef TRACK2_PACKET_BOUNDS
                            else if (usePackets) query = packetRay(localOrig, traceDir, interval, cell);
                        #endif
                    }
                #endif
                if (primIdx != PRIM_END || entityHead != PRIM_END) {
                    float bestTransT = bestT;
                    vec3 transFilter = vec3(1.0);
                    // Traverse the same prefix covered by the cell and group bounds.
                    // Keep entities in a separate loop so terrain-only rays avoid entity branches and register pressure.
                    const int maxPrims = TERRAIN_TRACE_MAX_PRIMITIVES;
                    for (int guard = 0; guard < maxPrims && primIdx != PRIM_END; ++guard) {
                        uint curIdx = primIdx;
                        #ifdef TRACK2_PACKET_BOUNDS
                        if (usePackets) {
                            // Skip empty packets together so lanes converge at
                            // the exact test. The builder already ends every
                            // packet chain at the 256th captured primitive.
                            while (candidates == 0u) {
                                candidates = packetCandidates(primIdx, query, nextPacket);
                                if (candidates != 0u) break;
                                primIdx = nextPacket;
                                if (primIdx == PRIM_END) break;
                            }
                            if (candidates == 0u) break;
                            uint lane = uint(findLSB(candidates)) >> 3u;
                            curIdx = PACKET_PRIMITIVE(primIdx, lane);
                            candidates &= candidates - 1u;
                            if (candidates == 0u) primIdx = nextPacket;
                        }
                        #endif
                        // The split layout keeps the next link and group bounds in one header.
                        #ifdef LUMI_OPAQUE_TERRAIN_TRACE
                            // Geometry and traversal data share one 32-byte record.
                            uvec4 geo = PRIM_GEO(curIdx);
                        #endif
                        uvec4 traversal = PRIM_TRAVERSAL(curIdx);
                        #ifdef TRACK2_PACKET_BOUNDS
                        if (!usePackets)
                        #endif
                        {
                            #ifdef TRACE_TERRAIN_GROUPS
                            if ((traversal.z & VOXEL_BOUNDS_VALID) != 0u) {
                                vec2 interval = voxelBoundsInterval(traversal.zw, vec3(vCoord), vOrigin, invDir, bestT);
                                if (interval.x > interval.y) {
                                    primIdx = traversal.z & PRIM_END;
                                    guard += TERRAIN_TRACE_GROUP_SIZE - 1;
                                    continue;
                                }
                            }
                            #endif
                            primIdx = traversal.y;
                        }
                        vec3 p0, e1, e2;
                        #ifndef LUMI_OPAQUE_TERRAIN_TRACE
                            uvec4 geo = PRIM_GEO(curIdx);
                        #endif
                        unpackScenePrimGeo(geo, traversal.x, p0, e1, e2);

                        vec3 pvec = cross(traceDir, e2);
                        float det = dot(e1, pvec);
                        if (abs(det) < 1e-7 || (det < 0.0 && hasReverseFace(traversal.x))) continue;
                        float invDet = 1.0 / det;

                        vec3 tvec = localOrig - p0;
                        float u = dot(tvec, pvec) * invDet;
                        bool reverseHalf = selectQuadHalf(traversal.x, localOrig, geo, e1, e2, pvec, invDet, tvec, u);
                        if (u < -1e-4 || u > 1.0001) continue;

                        vec3 qvec = cross(tvec, e1);
                        float v = dot(traceDir, qvec) * invDet;
                        if (v < -1e-4 || u + v > 1.0001) continue;
                        vec2 st = quadCoords(u, v, reverseHalf);
                        u = st.x; v = st.y;

                        float t = dot(e2, qvec) * invDet;
                        if (t <= 1e-4) continue;
                        #ifdef VOXEL_TRACE_VISIBILITY
                            // A segment ending on a planar primitive cannot cross it earlier.
                            // At grazing angles the distance test alone loses this invariant.
                            if (curIdx == targetPrimitive || t < tCur - 1e-3) continue;
                        #endif
                        if (t >= bestT) continue;

                        uvec4 packedShade = readScenePrimMaterial(curIdx);
                        uint material = packedShade.w;
                        bool primWater = scenePrimWater(material);
                        #ifdef LUMI_TRANSLUCENT_VGR_RECORD
                            if (passTranslucent && primWater) {
                                if (t < bestTransT) {
                                    bestTransT = t;
                                    transFilter = exp(-waterExtinction(unpackUnorm4x8(material).rgb));
                                }
                                continue;
                            }
                        #else
                            vec3 tintSrgb = unpackUnorm4x8(material).rgb;
                        #endif
                        vec2 hitUV = scenePrimHitUV(packedShade, u, v);
                        bool primTrans = scenePrimTranslucent(material);
                        float primEmit = unpackScenePrimEmission(material);
                        // Coverage, transmission and shading all use the ray's requested material LOD.
                        vec4 tex = primWater ? vec4(1.0) : textureLod(lumiBlockAtlas, hitUV, atlasLod);
                        if (!primWater && tex.a < 0.1) continue;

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

                        #ifdef VOXEL_TRACE_VISIBILITY
                            return vec3(0.0);
                        #else
                        winner = curIdx;
                        bestT = t;
                        #ifdef TRACK2_PACKET_BOUNDS
                            if (usePackets && nextPacket != PRIM_END && ((cell >> CELL_BASIS_SHIFT) & 3u) == 0u)
                                shortenPacketRay(query, localOrig + traceDir * t, stepPos);
                        #endif
                        #if defined(VOXEL_TRACE_KEEP_HIT_SAMPLE) && !defined(LUMI_VGR_RECORD_TRACE)
                            if (!primTrans) tex.a = 1.0;
                            hitSample = VoxelHitSample(cross(e1, e2), hitUV, vec4(tex.rgb * tintSrgb, tex.a), primEmit);
                        #endif
                        #endif // VOXEL_TRACE_VISIBILITY
                    }
                    #ifdef VOXEL_TRACE_ENTITIES
                    if (entityHead != PRIM_END && (winner & cubeHit) == 0u) {
                        uint eIdx = entityHead;
                        for (int guard = 0; guard < maxPrims && eIdx != PRIM_END; ++guard) {
                            uint curIdx = eIdx;
                            uvec4 traversal = PRIM_TRAVERSAL(curIdx);
                            eIdx = traversal.y;
                            vec3 p0, e1, e2;
                            uvec4 geo = PRIM_GEO(curIdx);
                            unpackScenePrimGeo(geo, traversal.x, p0, e1, e2);

                            vec3 pvec = cross(traceDir, e2);
                            float det = dot(e1, pvec);
                            if (abs(det) < 1e-7) continue;
                            float invDet = 1.0 / det;

                            vec3 tvec = localOrig - p0;
                            float u = dot(tvec, pvec) * invDet;
                            bool reverseHalf = selectQuadHalf(traversal.x, localOrig, geo, e1, e2, pvec, invDet, tvec, u);
                            if (u < -1e-4 || u > 1.0001) continue;

                            vec3 qvec = cross(tvec, e1);
                            float v = dot(traceDir, qvec) * invDet;
                            if (v < -1e-4 || u + v > 1.0001) continue;
                            vec2 st = quadCoords(u, v, reverseHalf);
                            u = st.x; v = st.y;

                            float t = dot(e2, qvec) * invDet;
                            if (t <= 1e-4 || t < tCur - 1e-3) continue;
                            bool coplanarEntity = (winner & (cubeHit | entityHit)) == entityHit && abs(t - bestT) <= 0.004;
                            if (!coplanarEntity && t >= bestT) continue;

                            uvec4 packedShade = readScenePrimMaterial(curIdx);
                            uint material = packedShade.w;
                            vec2 hitUV = scenePrimHitUV(packedShade, u, v);
                            vec4 tex = sampleEntityPatch(readScenePrimTexturePatch(curIdx), hitUV);
                            if (tex.a < (0.5 / 255.0)) continue;
                            bool primTrans = scenePrimTranslucent(material);
                            float primEmit = unpackScenePrimEmission(material);
                            #ifndef LUMI_TRANSLUCENT_VGR_RECORD
                                vec3 tintSrgb = unpackUnorm4x8(material).rgb;
                            #endif

                            if (passTranslucent && primTrans && primEmit <= 0.0 && tex.a < 0.98) {
                                if (t < bestTransT) {
                                    bestTransT = t;
                                    #ifdef LUMI_TRANSLUCENT_VGR_RECORD
                                        transFilter = evalGlassTransmittance(tex.rgb * unpackUnorm4x8(material).rgb, tex.a);
                                    #else
                                        transFilter = evalGlassTransmittance(tex.rgb * tintSrgb, tex.a);
                                    #endif
                                }
                                continue;
                            }

                            #if defined(VOXEL_TRACE_KEEP_HIT_SAMPLE) && !defined(LUMI_VGR_RECORD_TRACE)
                                vec3 candidateNormal = cross(e1, e2);
                            #endif
                            // Deterministic coplanar entity layer priority (e.g. banner base cloth vs dye vs patterns):
                            // bit 2: front-facing (det > 0) > back-facing
                            // bit 1: cutout/decal overlay (patch has transparent texels) > solid base
                            // bit 0: tinted dye layer > untinted white base
                            bool frontFace = det > 0.0;
                            bool hasCutout = scenePrimHasCutout(material);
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
                            #if defined(VOXEL_TRACE_KEEP_HIT_SAMPLE) && !defined(LUMI_VGR_RECORD_TRACE)
                                hitSample = VoxelHitSample(candidateNormal, hitUV, vec4(tex.rgb * tintSrgb, tex.a), primEmit);
                            #endif
                        }
                    }
                    #endif
                    if (bestTransT < bestT) {
                        throughput *= transFilter;
                    }
                }

                #ifndef VOXEL_TRACE_VISIBILITY
                if (winner != PRIM_END) {
                    #ifdef LUMI_VGR_RECORD_TRACE
                    uint slotFace = slot;
                    if ((winner & cubeHit) != 0u) slotFace |= uint(entryFace) << 24u;
                    return makeVoxelHitRecord(winner, slotFace, bestT, throughput);
                    #else
                    uint faceIdx = (winner & cubeHit) != 0u ? uint(entryFace) : 0u;
                    #ifdef VOXEL_TRACE_ENTITIES
                        bool shadeEntities = includeEntities;
                    #else
                        const bool shadeEntities = false;
                    #endif
                    if (!loadedTint) svTintAndSky = surfacePool.surfaces[slot].tintAndSky;
                    #ifdef VOXEL_TRACE_KEEP_HIT_SAMPLE
                        return finishVoxelSurfaceHit(winner, faceIdx, vCoord, svTintAndSky,
                                                     vOrigin, safeDir, bestT, throughput, hitSample, shadeEntities);
                    #else
                        return resolveVoxelSurfaceHit(winner, faceIdx, vCoord, svTintAndSky,
                                                      vOrigin, safeDir, bestT, throughput, atlasLod, invAtlasSize, shadeEntities);
                    #endif
                    #endif
                }
                #endif
                if (maxOf(throughput) < 0.015) {
                    #ifdef VOXEL_TRACE_VISIBILITY
                    return vec3(0.0);
                    #elif defined(LUMI_VGR_RECORD_TRACE)
                    return makeVoxelHitRecord(PRIM_END, 0u, 0.0, vec3(0.0));
                    #else
                    TraceHit result = makeMissHit();
                    result.throughput = vec3(0.0);
                    return result;
                    #endif
                }
            }
        }

        advanceOccupiedVoxel(voxelExitPlane, stepPos, vCoord, tCur, entryFace);
        #ifdef VOXEL_TRACE_VISIBILITY
            if (tCur >= targetDist) return throughput;
        #endif
    }

    #ifdef VOXEL_TRACE_VISIBILITY
    return vec3(0.0);
    #elif defined(LUMI_VGR_RECORD_TRACE)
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

#undef VOXEL_TRACE_ENTITIES
