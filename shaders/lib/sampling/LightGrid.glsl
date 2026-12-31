#ifndef LUMI_LIGHT_GRID_GLSL
#define LUMI_LIGHT_GRID_GLSL

#include "/lib/frame/Projection.glsl"
#include "/lib/surface/GBuffer.glsl"
#include "/lib/sampling/LightPage.glsl"

// ---- Pending-cell keys and build-job allocation (Luminolith DrainGrid/ScanGrid) ----
void lumQueuePendingKey(uvec2 key, vec3 anchor) {
    if (lumSampling.gridControl[1] >= LUM_MAX_PENDING_KEYS) return;
    uint bh = lumHashKey(key) & (LUM_GRID_HASH_BLOOM_BITS - 1u);
    uint mask = 1u << (bh & 31u);
    uint word = bh >> 5u;
    uint prev = atomicOr(lumSampling.pendingBloom[word], mask);
    if ((prev & mask) != 0u) return;
    uint idx = atomicAdd(lumSampling.gridControl[1], 1u);
    if (idx < LUM_MAX_PENDING_KEYS) {
        lumSampling.pendingA[idx] = uvec4(key.x, key.y, floatBitsToUint(anchor.x), floatBitsToUint(anchor.y));
        lumSampling.pendingB[idx] = uvec4(floatBitsToUint(anchor.z), 0u, 0u, 0u);
    }
}

void lumEnsureKeyQueued(uvec2 key, uint frameId, uint maxBatch, uint minEvictAge, uint jobFlags, vec3 anchor) {
    uint bucket = lumHashKey(key) & (LUM_GRID_BUCKETS - 1u);
    uint base = bucket * LUM_GRID_WAYS;
    uint victimSlot = 0xffffffffu;
    uint victimState = 0u;
    bool foundEmpty = false;
    uint oldestAge = 0u;
    for (uint w = 0u; w < LUM_GRID_WAYS; ++w) {
        uint s = base + w;
        uvec4 slot = lumSampling.gridSlots[s];
        if (slot.x == key.x && slot.y == key.y && (slot.z & (LUM_READY_BIT | LUM_PENDING_BIT)) != 0u) {
            lumSampling.gridSlots[s].w = frameId;
            return;
        }
        if (slot.z == 0u) {
            if (!foundEmpty) { foundEmpty = true; victimSlot = s; victimState = 0u; }
        } else if (!foundEmpty && (slot.z & LUM_PENDING_BIT) == 0u) {
            uint age = frameId - slot.w;
            if (age > minEvictAge && (victimSlot == 0xffffffffu || age > oldestAge)) {
                oldestAge = age; victimSlot = s; victimState = slot.z;
            }
        }
    }
    if (victimSlot == 0xffffffffu) return;
    uint reserved = uint(lumSampling.gridControl[3] == frameId);
    uint limit = min(maxBatch, LUM_MAX_BUILD_BATCH - reserved);
    if (lumSampling.gridControl[2] >= limit) return;

    uint bh = lumHashKey(key) & (LUM_GRID_HASH_BLOOM_BITS - 1u);
    uint bmask = 1u << (bh & 31u);
    uint bprev = atomicOr(lumSampling.buildBloom[bh >> 5u], bmask);
    if ((bprev & bmask) != 0u) return;

    uint prev = atomicCompSwap(lumSampling.gridSlots[victimSlot].z, victimState, LUM_PENDING_BIT);
    if (prev != victimState) return;

    uint ticket = atomicAdd(lumSampling.gridControl[2], 1u);
    if (ticket >= limit) {
        lumSampling.gridSlots[victimSlot].z = victimState;
        return;
    }
    lumSampling.buildQueue[ticket] = uvec4(victimSlot, key, jobFlags);
    atomicMax(lumSampling.gridControl[0], ticket + 1u);
    lumSampling.gridSlots[victimSlot].x = key.x;
    lumSampling.gridSlots[victimSlot].y = key.y;
    lumSampling.gridSlots[victimSlot].w = frameId;
    ivec3 cell;
    uint face, lod;
    lumUnpackLodKey(key, cell, face, lod);
    lumSampling.gridAnchor[victimSlot].xyz = floatBitsToUint(anchor - lumCellMinRel(cell, lod));
}

void lumDrainPendingGrid(uint tid) {
    if (emitterCandidateCount() == 0u) return;
    uint frameId = uint(frameCounter);
    if (frameId >= 16u && (frameId & 3u) != 0u) return;
    uint count = min(lumSampling.gridControl[1], LUM_MAX_PENDING_KEYS);
    if (tid < count) {
        uvec4 pa = lumSampling.pendingA[tid];
        uvec4 pb = lumSampling.pendingB[tid];
        uvec2 key = uvec2(pa.x, pa.y);
        if ((key.y & 0x80000000u) != 0u) {
            vec3 anchor = vec3(uintBitsToFloat(pa.z), uintBitsToFloat(pa.w), uintBitsToFloat(pb.x));
            uint maxB = (frameId < 16u) ? 32u : 16u;
            maxB = min(maxB, LUM_MAX_BUILD_BATCH);
            lumEnsureKeyQueued(key, frameId + 1u, maxB, 128u, 0u, anchor);
        }
    }
}

bool lumLookupCell(vec3 p, vec3 ng, bool allowEnqueue, out uint slotIdx, out uint count,
                   out float cellIrr, out float cellSunFrac) {
    slotIdx = 0u; count = 0u; cellIrr = 0.0; cellSunFrac = 0.0;
    if (emitterCandidateCount() == 0u) return false;
    uint lod = uint(lumSelectLod(p));
    ivec3 cell = lumCellCoords(p, lod);
    uint face = voxelFaceIndex(ng, true);
    uvec2 key = lumPackLodKey(cell, face, lod);
    uint bucket = lumHashKey(key) & (LUM_GRID_BUCKETS - 1u);
    uint base = bucket * LUM_GRID_WAYS;
    // Fetch all four ways without serial early exits. Retain the first match.
    uint state = 0u;
    for (uint w = 0u; w < LUM_GRID_WAYS; ++w) {
        uvec4 entry = lumSampling.gridSlots[base + w];
        if (state == 0u && entry.xy == key && (entry.z & LUM_READY_BIT) != 0u) {
            slotIdx = base + w;
            state = entry.z;
        }
    }
    if (state != 0u) {
        count = lumPageCount(state);
        cellIrr = lumPageIrradiance(state);
        cellSunFrac = lumPageSunFraction(state);
        lumSampling.gridSlots[slotIdx].w = uint(frameCounter) + 1u;
        return true;
    }
    if (allowEnqueue && lod == 0u) {
        // Luminolith queues only 2m secondary cells from lookup misses; higher
        // LODs are seeded by scanPrimaryGrid from the primary surface buffer.
        lumQueuePendingKey(key, p);
    }
    return false;
}

void lumScanPrimaryGridPixel(ivec2 px) {
    if (emitterCandidateCount() == 0u) return;
    ivec2 res = ivec2(screenSize());
    if (any(greaterThanEqual(px, res))) return;
    if (((px.x | px.y) & 1) != 0) return;
    float depth = texelFetch(depthtex1, px, 0).r;
    if (depth >= 0.999999) return;
    vec2 uv = (vec2(px) + 0.5) * texelSize();
    vec3 viewPos = screenToView(vec3(uv, depth));
    vec3 worldPos = viewToWorld(viewPos);
    GBufferMat mat = readGBuffer(px);
    if (mat.isHand) return;
    uint lod = uint(lumSelectLod(worldPos));
    ivec3 cell = lumCellCoords(worldPos, lod);
    uvec2 key = lumPackLodKey(cell, voxelFaceIndex(mat.geoNormal, true), lod);
    lumEnsureKeyQueued(key, uint(frameCounter) + 1u, LUM_MAX_BUILD_BATCH, 0u, 1u, worldPos);
}

void lumRequestCellDirect(vec3 p, vec3 ng, uint jobFlags, vec3 anchor) {
    if (emitterCandidateCount() == 0u) return;
    uint lod = uint(lumSelectLod(p));
    ivec3 cell = lumCellCoords(p, lod);
    uvec2 key = lumPackLodKey(cell, voxelFaceIndex(ng, true), lod);
    lumEnsureKeyQueued(key, uint(frameCounter) + 1u, LUM_MAX_BUILD_BATCH, 0u, jobFlags, anchor);
}

#endif
