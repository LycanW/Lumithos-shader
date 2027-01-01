#ifndef LUMI_SOURCE_PARTITION_GLSL
#define LUMI_SOURCE_PARTITION_GLSL

// Only invoked on overflow. The ordering key starts with the voxel, so
// consecutive ranges that fit can pass as a unit. Only a range straddling
// a capacity boundary needs exact comparisons of geometry and materials.
// The directory follows the source rows and is reused across domains.
const uint RANGE_SHIFT = 8u;
const uint RANGE_COUNT = (uint(TOTAL_VOXELS) + 255u) >> RANGE_SHIFT;
const uint RANGE_WORDS = (RANGE_COUNT + 31u) / 32u;
const uint RANGE_BASE = PRIM_END + FACE_RECORDS;
#define RANGE_COUNT_LINKS(i) scratch.rows[RANGE_BASE + (i)*3u]
#define RANGE_TEXELS_WIDE(i) scratch.rows[RANGE_BASE + (i)*3u + 1u]
#define RANGE_ORDER(i)       scratch.rows[RANGE_BASE + (i)*3u + 2u]
shared uint occupiedRanges[RANGE_WORDS];
shared uint freeSlots;
shared uint extraLinks;
shared uvec3 admittedCost;

uint sourceRange(uint id) {
    uint key = domain == SOURCE_ORDERED_FACES ? FACE_DATA(id - PRIM_END, 2u).x : PRIM_TRAVERSAL(id).y;
    return (key & SOURCE_CELL) >> RANGE_SHIFT;
}

void syncSources() {
    groupMemoryBarrier();
    barrier();
}

void countRange(uint id) {
    scratch.rows[id].y = SOURCE_INVALID;
    if (domain != SOURCE_ORDERED_FACES && (PRIM_TRAVERSAL(id).y & SOURCE_SECOND) != 0u) return;
    uint key = sourceRange(id);
    uvec3 cost = sourceCost(id);
    uint rank = atomicAdd(RANGE_COUNT_LINKS(key).x, 1u);
    if (rank == 0u) atomicOr(occupiedRanges[key >> 5u], 1u << (key & 31u));
    atomicAdd(RANGE_COUNT_LINKS(key).y, cost.x);
    if (cost.y != 0u) atomicAdd(RANGE_TEXELS_WIDE(key).x, cost.y);
    if (cost.z != 0u) atomicAdd(RANGE_TEXELS_WIDE(key).y, cost.z);
    scratch.rows[id].y = rank;
}

void reserveRanges(uint base) {
    uint first = base;
    for (uint word = 0u; word < RANGE_WORDS; ++word) {
        uint bits = occupiedRanges[word];
        while (bits != 0u) {
            uint key = word * 32u + uint(findLSB(bits));
            bits &= bits - 1u;
            RANGE_ORDER(key) = uvec2(first, 0u);
            first += RANGE_COUNT_LINKS(key).x;
        }
    }
}

void admitRanges(uvec3 capacity) {
    uvec3 used = uvec3(0u);
    for (uint word = 0u; word < RANGE_WORDS; ++word) {
        uint bits = occupiedRanges[word];
        while (bits != 0u) {
            uint key = word * 32u + uint(findLSB(bits));
            bits &= bits - 1u;
            uvec2 countLinks = RANGE_COUNT_LINKS(key);
            uvec3 cost = uvec3(countLinks.y, RANGE_TEXELS_WIDE(key));
            uvec3 remaining = capacity - used;
            if (all(lessThanEqual(cost, remaining))) {
                RANGE_ORDER(key).y = 1u;
                used += cost;
            } else if (remaining.x == 0u || (domain == SOURCE_ORDERED_ENTITIES && remaining.y == 0u)) {
                primPool.refused += countLinks.x;
            } else {
                heapBase = RANGE_ORDER(key).x;
                used += admitSources(countLinks.x, remaining);
            }
        }
    }
    admittedCost = used;
}

void assignSources(uint base, uint id) {
    bool face = domain == SOURCE_ORDERED_FACES;
    uint tag = face ? 0u : PRIM_TRAVERSAL(id).y;
    if (tag != SOURCE_INVALID) {
        uint root = id - uint((tag & SOURCE_SECOND) != 0u);
        if (RANGE_ORDER(sourceRange(root)).y != 0u || scratch.rows[id].y != SOURCE_INVALID) {
            uint count = face ? 1u : sourceLinks(PRIM_GEO(id), PRIM_TRAVERSAL(id).x);
            scratch.rows[id].y = count > 1u ? atomicAdd(extraLinks, count - 1u) : 0u;
            return;
        }
    }
    // Publication reads the decision word before touching a record. The
    // id of a refused source can safely be reused for another source's link.
    if (!face) {
        uint freeIndex = atomicAdd(freeSlots, 1u);
        scratch.rows[base + freeIndex].x = id;
    }
}

// One workgroup owns the arena until all decisions and link mappings have
// been published. The x and y words have separate, phase-specific owners.
uvec3 orderDomain(uint group, uint base, uint n, uvec3 capacity) {
    domain = group;
    uint lane = gl_LocalInvocationIndex;
    uint stride = gl_WorkGroupSize.x;
    if (lane == 0u) {
        primPool.ordered |= group;
        freeSlots = 0u;
        extraLinks = 0u;
    }
    for (uint i = lane; i < RANGE_WORDS; i += stride) occupiedRanges[i] = 0u;
    for (uint i = lane; i < RANGE_COUNT; i += stride) {
        RANGE_COUNT_LINKS(i) = uvec2(0u);
        RANGE_TEXELS_WIDE(i) = uvec2(0u);
    }
    syncSources();
    for (uint i = lane; i < n; i += stride) countRange(base + i);
    syncSources();
    if (lane == 0u) reserveRanges(base);
    syncSources();
    for (uint i = lane; i < n; i += stride) {
        uint id = base + i;
        uint rank = scratch.rows[id].y;
        if (rank == SOURCE_INVALID) continue;
        uint dst = RANGE_ORDER(sourceRange(id)).x + rank;
        scratch.rows[dst].x = id;
        scratch.rows[id].y = SOURCE_INVALID;
    }
    syncSources();
    if (lane == 0u) admitRanges(capacity);
    syncSources();
    for (uint i = lane; i < n; i += stride) assignSources(base, base + i);
    syncSources();
    for (uint i = freeSlots + lane; i < extraLinks; i += stride)
        scratch.rows[base + i].x = base + n + (i - freeSlots);
    uvec3 result = admittedCost;
    syncSources();
    return result;
}
#endif
