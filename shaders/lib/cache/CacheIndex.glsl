#ifndef LUMI_CACHE_INDEX_GLSL
#define LUMI_CACHE_INDEX_GLSL

#include "/lib/cache/SurfaceCacheStorage.glsl"
#include "/lib/cache/SurfaceCacheKey.glsl"

uint scHashBucket(uint key) {
    uint h = key * 0x9E3779B9u;
    h ^= h >> 16u;
    h *= 0x45D9F3Bu;
    h ^= h >> 16u;
    return h & (SC_NUM_BUCKETS - 1u);
}

uint scFindSlot(uint key, out uint emptyMask) {
    uint bucket = scHashBucket(key);
    uvec4 keys = SC_KEYS(bucket);
    const uvec4 bits = uvec4(1u, 2u, 4u, 8u);
    uvec4 freeWays = uvec4(equal(keys, uvec4(0u))) * bits;
    emptyMask = freeWays.x | freeWays.y | freeWays.z | freeWays.w;
    uvec4 matched = uvec4(equal(keys, uvec4(key))) * bits;
    uint mask = matched.x | matched.y | matched.z | matched.w;
    uint result = mask == 0u ? SC_TOTAL_SLOTS : bucket * SC_BUCKET_SIZE + uint(findLSB(mask));
    return result;
}

uint scFindSlot(uint key) {
    uint unused;
    return scFindSlot(key, unused);
}

// A published slot is immutable until prepare4. Reservations only go from
// zero to a single owner, including concurrent first hits on an empty way.
uint scReserve(uint key, uint slot, uint emptyMask, out bool first) {
    first = false;
    if (slot != SC_TOTAL_SLOTS) {
        if (SC_REQUEST(slot) == 0u)
            first = atomicCompSwap(SC_REQUEST(slot), 0u, key) == 0u;
        return slot;
    }
    uint base = scHashBucket(key) * SC_BUCKET_SIZE;
    while (emptyMask != 0u) {
        slot = base + uint(findLSB(emptyMask));
        uint claimed = SC_REQUEST(slot);
        if (claimed == 0u) {
            claimed = atomicCompSwap(SC_REQUEST(slot), 0u, key);
            first = claimed == 0u;
        }
        if (first || claimed == key) return slot;
        emptyMask &= emptyMask - 1u;
    }
    return SC_TOTAL_SLOTS;
}

uint lumSharcFindOrAlloc(vec3 p, vec3 ng, uint lod) {
    uint key = scSurfaceKey(p, ng, lod);
    uint emptyMask;
    uint slot = scFindSlot(key, emptyMask);
    bool first;
    return scReserve(key, slot, emptyMask, first);
}

#endif
