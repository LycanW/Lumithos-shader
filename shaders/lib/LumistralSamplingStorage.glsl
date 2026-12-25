#ifndef LIB_LUMISTRAL_SAMPLING_STORAGE_GLSL
#define LIB_LUMISTRAL_SAMPLING_STORAGE_GLSL

#include "/lib/Resources.glsl"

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
const uint LUM_GRID_HASH_BLOOM_BITS = 65536u;

const uint LUM_PG_BUCKETS        = 8192u;
const uint LUM_PG_WAYS           = 4u;
const uint LUM_PG_SLOTS          = LUM_PG_BUCKETS * LUM_PG_WAYS; // 32768
const uint LUM_PG_TREE_STRIDE    = 48u;
const float LUM_PG_RAD_SCALE     = 16384.0;

struct LumAliasSlot {
    float threshold;
    uint  primaryEmitter;
    uint  aliasPacked;
    float primaryProb;
};

struct LumGuideMeta {
    uint sig;
    uint lastFrame;
    uint accumCount;
    float totalSamples;
};

struct LumSurface {
    vec3 albedo;
    vec3 n;
    vec3 geometric;
    float rough;
    float metal;
    float f0Raw;
    vec3 f0;
    float ao;
    vec3 emission;
};

layout(std430, binding = 10) coherent buffer LumistralSamplingBuffer {
    uvec4 gridSlots[LUM_GRID_SLOTS];            // x=keyLo y=keyHi z=state w=lastFrame
    uvec4 gridAnchor[LUM_GRID_SLOTS];           // xyz=floatBits(anchor) w=hasAnchor
    uvec4 gridAlias[LUM_GRID_SLOTS * LUM_GRID_K]; // AliasSlot words
    uint  gridHash[LUM_GRID_SLOTS * LUM_GRID_HASH_SIZE];
    uvec4 pendingA[LUM_MAX_PENDING_KEYS];       // x=keyLo y=keyHi z=floatBits(ax) w=floatBits(ay)
    uvec4 pendingB[LUM_MAX_PENDING_KEYS];       // x=floatBits(az) y=flags z,w=unused
    uvec4 buildQueue[LUM_MAX_BUILD_BATCH];      // x=slot y=keyLo z=keyHi w=flags
    uint  pendingBloom[LUM_GRID_HASH_BLOOM_BITS / 32u]; // 2048 words
    uint  gridControl[4];                        // [0] valid job count, [1] pendingKey count, [2] job allocator
    // Plan B online path-guide quadtree.
    uint  guideTree[LUM_PG_SLOTS * LUM_PG_TREE_STRIDE];
    uint  guideAccum[LUM_PG_SLOTS * 64u];
    uint  guideEma[LUM_PG_SLOTS * 32u];
    LumGuideMeta guideMeta[LUM_PG_SLOTS];
    uint  guideDirty[LUM_PG_SLOTS];
    uint  guideControl[4];                       // [0] dirty count
} lumSampling;

// Simple deterministic 32-bit mixing, same family as Luminolith's mixBits.
uint lumMixBits(uint x) {
    x ^= x >> 16u; x *= 0x7feb352du;
    x ^= x >> 15u; x *= 0x846ca68bu;
    return x ^ (x >> 16u);
}

float lumRand(inout uint rng) {
    rng += 0x9e3779b9u;
    return float(lumMixBits(rng) >> 8u) * (1.0 / 16777216.0);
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
    cell = ivec3(int(x) - 262144, int(y) - 262144, int(z) - 262144);
    face = (key.y >> 25u) & 7u;
    lod = (key.y >> 28u) & 3u;
}

uint lumHashKey(uvec2 key) {
    uint a = key.y + 0x9e3779b9u;
    a ^= a >> 16u; a *= 0x7feb352du;
    a ^= a >> 15u; a *= 0x846ca68bu;
    a ^= a >> 16u;
    return lumMixBits(key.x ^ a);
}

void lumResetSamplingStorageAt(uint linearIndex, uint linearStride) {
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
    for (uint i = linearIndex; i < LUM_GRID_HASH_BLOOM_BITS / 32u; i += linearStride) {
        lumSampling.pendingBloom[i] = 0u;
    }
    if (linearIndex < 4u) lumSampling.gridControl[linearIndex] = 0u;

    // Reset the online guide tree and dirty queue.
    for (uint i = linearIndex; i < LUM_PG_SLOTS; i += linearStride) {
        lumSampling.guideMeta[i] = LumGuideMeta(0u, 0u, 0u, 0.0);
        lumSampling.guideDirty[i] = 0u;
    }
    for (uint i = linearIndex; i < LUM_PG_SLOTS * LUM_PG_TREE_STRIDE; i += linearStride) {
        lumSampling.guideTree[i] = 0u;
    }
    for (uint i = linearIndex; i < LUM_PG_SLOTS * 64u; i += linearStride) {
        lumSampling.guideAccum[i] = 0u;
    }
    for (uint i = linearIndex; i < LUM_PG_SLOTS * 32u; i += linearStride) {
        lumSampling.guideEma[i] = 0u;
    }
    if (linearIndex < 4u) lumSampling.guideControl[linearIndex] = 0u;
}

#endif

