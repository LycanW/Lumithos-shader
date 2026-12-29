#ifndef LIB_LUMISTRAL_SAMPLING_STORAGE_GLSL
#define LIB_LUMISTRAL_SAMPLING_STORAGE_GLSL

#include "/lib/LumistralCommon.glsl"

// Persistent storage for the port of Luminolith's live sampling system:
// Plan A dynamic LOD light grid (alias tables + reverse hash) and
// Plan B online 8x8 Morton path-guiding quadtree.
// Binding 10 is dedicated to these tables. World-space radiance cache (SHaRC)
// continues to live in binding 2 (SurfaceCacheStorage.glsl).

const uint LUM_GRID_BUCKETS      = 4096u;
const uint LUM_GRID_WAYS         = 4u;
const uint LUM_GRID_SLOTS        = LUM_GRID_BUCKETS * LUM_GRID_WAYS; // 16384
const uint LUM_GRID_K            = 64u;
const uint LUM_GRID_HASH_SIZE    = 128u;
const uint LUM_MAX_PENDING_KEYS  = 4096u;
// The algorithm uses Luminolith's per-cell visibility/sun probes; the per-frame
// batch is throttled because Lumithos traces voxels on the CPU-style DDA and a
// full 1024-cell burst can exceed the OpenGL driver's GPU watchdog timeout.
const uint LUM_MAX_BUILD_BATCH   = 8u;
const uint LUM_SHARC_UPDATE_STRIDE = 32u; // process 1/32 of 5x5 screen tiles per frame
const uint LUM_READY_BIT         = 0x80000000u;
const uint LUM_PENDING_BIT       = 0x40000000u;
const uint LUM_PRIMARY_BIT       = 0x10000000u;
const uint LUM_GRID_HASH_BLOOM_BITS = 65536u;

const uint LUM_PG_BUCKETS        = 8192u;
const uint LUM_PG_WAYS           = 4u;
const uint LUM_PG_SLOTS          = LUM_PG_BUCKETS * LUM_PG_WAYS; // 32768
const uint LUM_PG_TREE_STRIDE    = 48u;
const float LUM_PG_RAD_SCALE     = 16384.0;
const uint LUM_PG_STALE_FRAMES   = 24u;

struct LumGuideMeta {
    uint sig;
    uint lastFrame;
    uint accumCount;
    float totalSamples;
};

// Keep the hot grid directory contiguous. One runtime-sized array holds the
// payloads so a GL linker need not expand millions of fixed array elements.
// The two indices are independent. The ratio only determines storage layout.
const uint LUM_GUIDES_PER_PAGE = LUM_PG_SLOTS / LUM_GRID_SLOTS;
struct LumGuideData {
    LumGuideMeta meta;
    uint tree[LUM_PG_TREE_STRIDE];
    uint accum[64];
    uint ema[32];
};

struct LumSamplingPage {
    uvec4 aliases[LUM_GRID_K]; // threshold, world emitter key, alias slot, primary probability
    uint reverseHash[LUM_GRID_HASH_SIZE];
    LumGuideData guides[LUM_GUIDES_PER_PAGE];
};

layout(std430, binding = 10) coherent buffer LumistralSamplingBuffer {
    uvec4 gridSlots[LUM_GRID_SLOTS];            // x=keyLo y=keyHi z=state w=lastFrame
    uvec4 gridAnchor[LUM_GRID_SLOTS];           // xyz=point relative to cell minimum, w=published emitter revision
    uvec4 pendingA[LUM_MAX_PENDING_KEYS];       // x=keyLo y=keyHi z=floatBits(ax) w=floatBits(ay)
    uvec4 pendingB[LUM_MAX_PENDING_KEYS];       // x=floatBits(az) y=flags z,w=unused
    uvec4 buildQueue[LUM_MAX_BUILD_BATCH];      // x=slot y=keyLo z=keyHi w=flags
    uint  refreshRanks[LUM_MAX_BUILD_BATCH];    // age * LUM_GRID_SLOTS + slot; 0 = vacant
    uint  pendingBloom[LUM_GRID_HASH_BLOOM_BITS / 32u]; // lookup misses
    uint  buildBloom[LUM_GRID_HASH_BLOOM_BITS / 32u];   // admitted jobs
    uint  gridControl[4];                        // [0] new jobs, [1] pending keys, [2] allocator, [3] refresh reservation frame
    // Plan B online path-guide quadtree.
    uint  guideDirty[LUM_PG_SLOTS];
    uint  guideControl[4];                       // [0] dirty count
    LumSamplingPage pages[];                    // LUM_GRID_SLOTS entries
} lumSampling;

#define LUM_GUIDE_AT(i) lumSampling.pages[(i) / LUM_GUIDES_PER_PAGE].guides[(i) % LUM_GUIDES_PER_PAGE]

// New cells already own their tickets. prepare3 elects one existing page
// per unused ticket without modifying the published table during selection.
bool lumLoadGridJob(uint ticket, out uvec4 job) {
    if (ticket < lumSampling.gridControl[0]) {
        job = lumSampling.buildQueue[ticket];
        return true;
    }
    uint rank = lumSampling.refreshRanks[ticket];
    if (rank == 0u) return false;
    uint slot = rank % LUM_GRID_SLOTS;
    uvec4 page = lumSampling.gridSlots[slot];
    job = uvec4(slot, page.xy, uint((page.z & LUM_PRIMARY_BIT) != 0u));
    return true;
}

// Only the frame boundary can recycle a guide. A deferred path keeps its
// slot from the initial lookup through the final training splat.
void lumRetireGuide(uint slot) {
    if (slot >= LUM_PG_SLOTS) return;
    LumGuideMeta meta = LUM_GUIDE_AT(slot).meta;
    if (meta.sig == 0u || meta.accumCount != 0u ||
        uint(frameCounter) - meta.lastFrame <= LUM_PG_STALE_FRAMES) return;
    LUM_GUIDE_AT(slot).meta = LumGuideMeta(0u, 0u, 0u, 0.0);
    // A fresh resolve replaces every EMA/tree word before publishing the root.
    LUM_GUIDE_AT(slot).tree[44u] = 0u;
}

// ---- Luminolith Plan A/B shared cell-layout helpers ----
float lumSelectLod(vec3 p) {
    float r2 = dot(p, p);
    if (r2 < 16.0 * 16.0) return 0.0;
    if (r2 < 40.0 * 40.0) return 1.0;
    if (r2 < 96.0 * 96.0) return 2.0;
    return 3.0;
}

float lumCellSize(uint lod) { return float(2u << lod); }

ivec3 lumFloorDiv(ivec3 a, int s) {
    ivec3 q = a / s;
    ivec3 r = a - q * s;
    return q - ivec3(lessThan(r, ivec3(0)));
}

ivec3 lumWorldBlock(vec3 p) {
    return cameraPositionInt + ivec3(floor(p + cameraPositionFract));
}

ivec3 lumCellCoords(vec3 p, uint lod) {
    int cs = 2 << (lod & 3u);
    return lumFloorDiv(lumWorldBlock(p), cs);
}

vec3 lumCellMinRel(ivec3 cell, uint lod) {
    int cs = 2 << (lod & 3u);
    ivec3 rel = cell * cs - cameraPositionInt;
    return vec3(rel) - cameraPositionFract;
}

uint lumNormalToFace(vec3 n) {
    vec3 a = abs(n);
    if (a.x >= a.y && a.x >= a.z) return n.x >= 0.0 ? 0u : 1u;
    if (a.y >= a.z) return n.y >= 0.0 ? 2u : 3u;
    return n.z >= 0.0 ? 4u : 5u;
}

vec3 lumFaceToNormal(uint face) {
    if (face == 0u) return vec3( 1.0,  0.0,  0.0);
    if (face == 1u) return vec3(-1.0,  0.0,  0.0);
    if (face == 2u) return vec3( 0.0,  1.0,  0.0);
    if (face == 3u) return vec3( 0.0, -1.0,  0.0);
    if (face == 4u) return vec3( 0.0,  0.0,  1.0);
    return vec3(0.0, 0.0, -1.0);
}

void lumFaceBasis(uint face, out vec3 T, out vec3 B, out vec3 N) {
    if (face == 0u)      { N = vec3( 1.0,  0.0,  0.0); T = vec3( 0.0, 1.0, 0.0); B = vec3(0.0, 0.0,  1.0); }
    else if (face == 1u) { N = vec3(-1.0,  0.0,  0.0); T = vec3( 0.0, 1.0, 0.0); B = vec3(0.0, 0.0, -1.0); }
    else if (face == 2u) { N = vec3( 0.0,  1.0,  0.0); T = vec3( 1.0, 0.0, 0.0); B = vec3(0.0, 0.0,  1.0); }
    else if (face == 3u) { N = vec3( 0.0, -1.0,  0.0); T = vec3( 1.0, 0.0, 0.0); B = vec3(0.0, 0.0, -1.0); }
    else if (face == 4u) { N = vec3( 0.0,  0.0,  1.0); T = vec3( 1.0, 0.0, 0.0); B = vec3(0.0, 1.0,  0.0); }
    else                 { N = vec3( 0.0,  0.0, -1.0); T = vec3(-1.0, 0.0, 0.0); B = vec3(0.0, 1.0,  0.0); }
}

uvec2 lumPackLodKey(ivec3 cell, uint face, uint lod) {
    uint x = uint(cell.x + 262144) & 0x7ffffu;
    uint y = uint(cell.y + 262144) & 0x7ffffu;
    uint z = uint(cell.z + 262144) & 0x7ffffu;
    uint lo = x | (y << 19u);
    uint hi = (y >> 13u) | (z << 6u) | ((face & 7u) << 25u) | ((lod & 3u) << 28u) | 0x80000000u;
    return uvec2(lo, hi);
}

void lumUnpackLodKey(uvec2 key, out ivec3 cell, out uint face, out uint lod) {
    uint x = key.x & 0x7ffffu;
    uint y = (key.x >> 19u) | ((key.y & 0x3fu) << 13u);
    uint z = (key.y >> 6u) & 0x7ffffu;
    face = (key.y >> 25u) & 7u;
    lod = (key.y >> 28u) & 3u;
    // Each axis stores a biased, wrapping 19-bit cell coordinate. Reconstruct
    // the period containing the camera, including on a wrap boundary.
    ivec3 origin = cameraPositionInt >> int(1u + lod);
    cell = origin + ((ivec3(x, y, z) - origin) & 0x7ffff) - 262144;
}

uint lumHashKey(uvec2 key) {
    uint a = key.y + 0x9e3779b9u;
    a ^= a >> 16u; a *= 0x7feb352du;
    a ^= a >> 15u; a *= 0x846ca68bu;
    a ^= a >> 16u;
    return lumMixBits(key.x ^ a);
}

// A recorded miss must still be eligible for admission as a build job.
void lumResetSamplingQueuesAt(uint linearIndex, uint linearStride) {
    for (uint i = linearIndex; i < LUM_GRID_HASH_BLOOM_BITS / 32u; i += linearStride) {
        lumSampling.pendingBloom[i] = 0u;
        lumSampling.buildBloom[i] = 0u;
    }
    if (linearIndex < LUM_MAX_BUILD_BATCH) lumSampling.refreshRanks[linearIndex] = 0u;
    if (linearIndex < 3u) lumSampling.gridControl[linearIndex] = 0u;
    if (linearIndex < 4u) lumSampling.guideControl[linearIndex] = 0u;
}

void lumResetSamplingStorageAt(uint linearIndex, uint linearStride) {
    lumResetSamplingQueuesAt(linearIndex, linearStride);
    if (linearIndex == 0u) lumSampling.gridControl[3] = 0u;
    // Clear light-grid slot identities, pending queue and bloom (alias tables are
    // ignored while slot keys are zero).
    for (uint i = linearIndex; i < LUM_GRID_SLOTS; i += linearStride) {
        lumSampling.gridSlots[i] = uvec4(0u);
        lumSampling.gridAnchor[i] = uvec4(0u);
    }
    for (uint i = linearIndex; i < LUM_MAX_PENDING_KEYS; i += linearStride) {
        lumSampling.pendingA[i] = uvec4(0u);
        lumSampling.pendingB[i] = uvec4(0u);
    }

    // Reset the online guide tree and dirty queue.
    for (uint i = linearIndex; i < LUM_PG_SLOTS; i += linearStride) {
        LUM_GUIDE_AT(i).meta = LumGuideMeta(0u, 0u, 0u, 0.0);
        lumSampling.guideDirty[i] = 0u;
    }
    for (uint i = linearIndex; i < LUM_PG_SLOTS * LUM_PG_TREE_STRIDE; i += linearStride) {
        LUM_GUIDE_AT(i / LUM_PG_TREE_STRIDE).tree[i % LUM_PG_TREE_STRIDE] = 0u;
    }
    for (uint i = linearIndex; i < LUM_PG_SLOTS * 64u; i += linearStride) {
        LUM_GUIDE_AT(i / 64u).accum[i % 64u] = 0u;
    }
    for (uint i = linearIndex; i < LUM_PG_SLOTS * 32u; i += linearStride) {
        LUM_GUIDE_AT(i / 32u).ema[i % 32u] = 0u;
    }
}

#endif

