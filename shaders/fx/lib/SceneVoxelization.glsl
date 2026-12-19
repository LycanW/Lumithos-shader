void writeTintAndSky(uint slot, vec3 avgColor, float avgSky, bool isTinted, uint emissive4) {
    uint packedTint = packTintAndSky(isTinted ? avgColor : vec3(1.0), avgSky);
    if (isTinted && emissive4 == 0u) {
        #ifdef VOXEL_EMITTER_LIST
        // A concurrent face may already have claimed the light slot. Preserve
        // its flag rather than losing it to a plain tint store.
        uint previous = surfacePool.surfaces[slot].tintAndSky;
        uint observed;
        do {
            uint desired = (previous & EMISSIVE_VOXEL_FLAG) | packedTint;
            observed = atomicCompSwap(surfacePool.surfaces[slot].tintAndSky, previous, desired);
            if (observed == previous) break;
            previous = observed;
        } while (true);
        #else
        surfacePool.surfaces[slot].tintAndSky = packedTint;
        #endif
    } else {
        atomicMax(surfacePool.surfaces[slot].tintAndSky, packedTint);
    }
}

bool triangleOverlapsVoxelGrid(vec3 p0, vec3 p1, vec3 p2, out vec3 lo, out vec3 hi) {
    lo = min(p0, min(p1, p2));
    hi = max(p0, max(p1, p2));
    return all(greaterThanEqual(hi, vec3(0.0))) &&
           all(lessThan(lo, vec3(VOXEL_RES_XZ, VOXEL_RES_Y, VOXEL_RES_XZ)));
}

void voxelizeTriangle(vec3 rawMin, vec3 rawMax, bool isWater, bool isEntity, uint emissive4) {
    vec3 vp0 = vVoxelPos[0];
    vec3 vp1 = vVoxelPos[1];
    vec3 vp2 = vVoxelPos[2];

    vec3 e1 = vp1 - vp0;
    vec3 e2 = vp2 - vp0;
    vec3 rawNormal = cross(e1, e2);
    float area2 = length(rawNormal);
    if (area2 < 1e-5) return;
    vec3 faceNormal = rawNormal / area2;

    bool isTranslucent = (renderStage == MC_RENDER_STAGE_TERRAIN_TRANSLUCENT);
    vec3 avgColor = (vColor[0].rgb + vColor[1].rgb + vColor[2].rgb) * (1.0 / 3.0);
    float avgSky  = (vSkyLight[0] + vSkyLight[1] + vSkyLight[2]) * (1.0 / 3.0);
    bool isTinted = minOf(avgColor) < 0.99;

    // ---- Classify: Track 1 (Axis-Aligned Full-Cube Outer Face) vs Track 2 (Non-Cube Primitive) ----
    vec3 centroidPos = (vp0 + vp1 + vp2) * (1.0 / 3.0);
    ivec3 vCoord = ivec3(floor(centroidPos - faceNormal * 0.004));
    bool isTrack1 = false;
    uint faceIdx  = normalToFaceIndex(faceNormal);
    vec3 localSum = vec3(0.0);

    // Keep water on Track 2 even for flat faces so its material tag and biome tint are per triangle.
    if (!isWater && !isEntity && inVoxelBounds(vCoord) && maxOf(abs(faceNormal)) > 0.999) {
        vec3 local0 = vp0 - vec3(vCoord);
        vec3 local1 = vp1 - vec3(vCoord);
        vec3 local2 = vp2 - vec3(vCoord);

        vec3 nAbs = abs(faceNormal);
        float expectedBoundary = dot(faceNormal, vec3(1.0)) > 0.0 ? 1.0 : 0.0;
        float d0 = abs(dot(local0, nAbs) - expectedBoundary);
        float d1 = abs(dot(local1, nAbs) - expectedBoundary);
        float d2 = abs(dot(local2, nAbs) - expectedBoundary);

        vec3 bMin = min(local0, min(local1, local2));
        vec3 bMax = max(local0, max(local1, local2));
        vec3 span = bMax - bMin;

        bool onPlane = max(d0, max(d1, d2)) < 0.005;
        bool fullSpan = all(lessThan(abs((span + nAbs) - vec3(1.0)), vec3(0.006)))
                     && all(greaterThanEqual(bMin, vec3(-0.005)))
                     && all(lessThanEqual(bMax, vec3(1.005)));
        isTrack1 = onPlane && fullSpan;
        localSum = local0 + local1 + local2;
    }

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
            #ifdef VOXEL_EMITTER_LIST
            bool emits = emissive4 > 0u;
            #ifndef SHADOW_ENTITY_PROGRAM
                emits = emits || cubeAtlasMayEmit(desc, ivec2(atlasRes));
            #endif
            if (emits) registerEmissiveVoxel(slot, vCoord);
            #endif
            return;
        }
    }

    // ---- Track 2: Non-Cube / Cross-Voxel Primitives (Exact AABB Registration) ----
    // Inset AABB by 1e-4 so single-voxel quads touching [0, 1] (like ladders!) register ONLY
    // in their true owning voxel instead of spilling into 4 neighbors (4x less primPool load!),
    // while genuinely cross-voxel geometry still registers in every voxel it overlaps.
    // Entity surfaces may lie exactly on a cell boundary and have no owning block.
    vec3 triMin = isEntity ? rawMin - vec3(1e-4) : rawMin - faceNormal * 0.002 + vec3(1e-4);
    vec3 triMax = isEntity ? rawMax + vec3(1e-4) : rawMax - faceNormal * 0.002 - vec3(1e-4);
    triMax = max(triMax, triMin);
    ivec3 gridMax = ivec3(VOXEL_RES_XZ - 1, VOXEL_RES_Y - 1, VOXEL_RES_XZ - 1);
    ivec3 cellMin = max(ivec3(floor(triMin)), ivec3(0));
    ivec3 cellMax = min(ivec3(floor(triMax)), gridMax);
    if (any(greaterThan(cellMin, cellMax))) return;

    if (!isEntity) cellMax = min(cellMax, cellMin + ivec3(1));
    float planeLimit = dot(abs(faceNormal), vec3(0.5)) + 0.01;
    if (maxOf(abs(e1)) > 1.99 || maxOf(abs(e2)) > 1.99) return;

    #ifdef CAPTURE_ENTITY_TRIANGLES
        vec2 entityUV[3];
        uint texturePatch = 0u;
        uint entitySky = 0u;
        uint entityPose = 0u;
        vec4 heldLightMoment;
        bool entityCutout = false;
        #ifdef ENTITY_REFLECTION_HISTORY
            bool recordedPose = false;
        #endif
        if (isEntity) {
            if (!captureEntityTexture(area2, entityUV, texturePatch, heldLightMoment, entityCutout)) return;
            entitySky = uint(round(saturate(avgSky) * 15.0));
            #ifdef ENTITY_REFLECTION_HISTORY
                entityPose = entityTrianglePose(vp0, vp1, vp2);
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
                bool mergeQuad = false;
                #ifdef LUMI_TERRAIN_QUADS
                    // Merge only when both owners passed the original per-cell registration tests.
                    uint lane = gl_SubgroupInvocationID;
                    uint other = lane ^ 2u;
                    uvec4 live = subgroupBallot(true);
                    bool paired = subgroupBallotBitExtract(live, other);
                    uint src = paired ? other : lane;
                    vec3 fourth = subgroupShuffle(vp1, src);
                    vec2 uv3 = subgroupShuffle(vTexCoord[1], src);
                    uint tint = packTintAndSky(avgColor, avgSky) | (uint(isTinted) << 31u);
                    uint peerTint = subgroupShuffle(tint, src);
                    // Match the precision of ScenePrim instead of exact transformed floats.
                    vec3 edge = sceneSnorm(e1);
                    vec3 diag = sceneSnorm(e2);
                    vec3 side2 = e2 - e1;
                    vec3 opposite = subgroupShuffle(edge, src);
                    uint peerEmissive4 = subgroupShuffle(emissive4, src);
                    float edgeLen2 = dot(e1, e1) * dot(side2, side2);
                    bool ortho = edgeLen2 > 0.0 && dot(e1, side2) * dot(e1, side2) <= 1e-4 * edgeLen2;
                    bool sameShape = all(equal(edge, -opposite)) && ortho
                                  && all(lessThan(abs(vp0 - fourth + (vp2 - vp1)), vec3(0.5 / 16383.5)));
                    ivec2 uvA = quadAtlasCoord(vTexCoord[0]);
                    ivec2 uvB = quadAtlasCoord(vTexCoord[1]);
                    ivec2 uvC = quadAtlasCoord(vTexCoord[2]);
                    ivec2 uvD = quadAtlasCoord(uv3);
                    bool affine = all(lessThanEqual(abs(uvA + uvC - (uvB + uvD)), ivec2(1)));
                    uint otherSlot = subgroupShuffle(slot, src);
                    bool eligible = paired && slot == otherSlot && !isWater && !isTranslucent
                                 && emissive4 == peerEmissive4
                                 && sameShape && affine && tint == peerTint;
                    uint ok = subgroupShuffle(uint(eligible), src);
                    mergeQuad = eligible && ok != 0u;
                    if (mergeQuad && (lane & 2u) != 0u) continue;
                #endif

                #ifdef CAPTURE_ENTITY_TRIANGLES
                    if (isEntity) {
                        if (!registerEntityTriangle(c, slot, local0, e1, e2, entityUV, avgColor, entitySky, texturePatch, entityPose, entityCutout)) return;
                        #ifdef SHADOW_ENTITY_PROGRAM
                            if (heldLightMoment.w > 0.0) {
                                recordHeldLight(heldLightMoment);
                                heldLightMoment.w = 0.0;
                            }
                        #endif
                        #ifdef ENTITY_REFLECTION_HISTORY
                            if (!recordedPose) {
                                atomicOr(ENTITY_POSE_BITS_AT(entityPoseWord(entityPose, frameCounter)), 1u << (entityPose & 31u));
                                recordedPose = true;
                            }
                        #endif
                        continue;
                    }
                #endif
                imageStore(voxelGridImg, c, uvec4(1u));
                if (!isWater) {
                    writeTintAndSky(slot, avgColor, avgSky, isTinted, emissive4);
                    #ifdef VOXEL_EMITTER_LIST
                    bool emits = emissive4 > 0u;
                    #ifndef SHADOW_ENTITY_PROGRAM
                        emits = emits || triAtlasMacroMayEmit(vTexCoord[0], vTexCoord[1], vTexCoord[2], ivec2(textureSize(gtexture, 0)));
                    #endif
                    if (emits) registerEmissiveVoxel(slot, c);
                    #endif
                }

                uint pIdx = atomicAdd(primPool.primCount, 1u);
                if (pIdx >= terrainPrimitiveCapacity()) return;

                uint prevHead = atomicExchange(surfacePool.surfaces[slot].primHead, pIdx);
                ScenePrim record = packScenePrim(
                    local0, e1, e2,
                    vTexCoord[0], vTexCoord[1], vTexCoord[2],
                    avgColor, emissive4, isTranslucent, isWater, prevHead
                );
                if (mergeQuad) record.traversal.x |= quadAnchorBits(local0, e2, vp2 - vec3(c));
                writeScenePrimitive(pIdx, record);
            }
        }
    }
}
