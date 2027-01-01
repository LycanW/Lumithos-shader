#ifndef LUMI_TERRAIN_CAPTURE_GLSL
#define LUMI_TERRAIN_CAPTURE_GLSL

#include "/lib/scene/SceneCoverage.glsl"
#include "/lib/lighting/EmitterStorage.glsl"
#define LUMI_SCRATCH_TERRAIN
#include "/lib/scene/SceneScratch.glsl"

// One page covers 64 disjoint ranges of four indices. The start of a
// Sodium draw need not be four-aligned. Derive the corner relative to
// BaseVertex, then use the absolute start in the region's vertex arena.
// The 1024-block period is larger than the largest captured extent plus
// the two end regions. Distinct material passes own different arenas.
const uint INVALID_TERRAIN = 0xffffffffu;
const uint TERRAIN_WATER = 16u;
const uint TERRAIN_TRANSLUCENT = 32u;
const uint TERRAIN_WATER_TOP = 64u;
const uint TERRAIN_GROUND = 128u;

uint terrainToken(uint pageKey, uint face) {
    uint start = terrainHashMix(pageKey) & (TERRAIN_PAGES - 1u);
    for (uint i = 0u; i < TERRAIN_PAGES; ++i) {
        uint index = (start + i) & (TERRAIN_PAGES - 1u);
        uint key = atomicCompSwap(terrainScratch.rows[index].x, 0u, pageKey);
        if (key == 0u) atomicAdd(terrainScratch.pageCount, 1u);
        if (key == 0u || key == pageKey) return (index << 6u) | (face & 63u);
    }
    atomicOr(primPool.captureLoss, SOURCE_STAGING_PAGES);
    return INVALID_TERRAIN;
}

// The same claim is used by inline and deferred assembly, including
// hardware replay of individual vertices, or even the entire source quad.
bool claimTerrainFace(uint token) {
    uint bit = 1u << (token & 31u);
    uint prior = atomicOr(terrainScratch.rows[token >> 6u][1u + ((token >> 5u) & 1u)], bit);
    return (prior & bit) == 0u;
}

bool claimedTerrainFace(uint token) {
    return (terrainScratch.rows[token >> 6u][1u + ((token >> 5u) & 1u)] & (1u << (token & 31u))) != 0u;
}

// Preserve the submitted position and UV floats. Sodium tint and raw sky
// light are bytes. No geometric or material approximation on the slow path.
struct TerrainVertex {
    vec3 position;
    vec2 uv;
    uint tintSky;
    uint flags;
};

uint primaryCorners() {
    return (uint(terrainScratch.rows.length()) - TERRAIN_START) / 2u;
}

// The previous frame has finished consuming surface proposals. Reuse
// their storage for split draws until shadowcomp retires every corner.
// The directory and list heads remain in binding 9 throughout capture.
uint cornerCapacity() {
    return primaryCorners() + EMITTER_MASK_PAIRS/4u;
}

void storeTerrainCorner(uint index, uvec4 a, uvec4 b) {
    uint base = primaryCorners();
    if (index < base) {
        terrainScratch.rows[TERRAIN_START + 2u*index] = a;
        terrainScratch.rows[TERRAIN_START + 2u*index + 1u] = b;
    } else {
        uint offset = 4u*(index-base);
        MASK_PAIR(offset) = a.xy;
        MASK_PAIR(offset+1u) = a.zw;
        MASK_PAIR(offset+2u) = b.xy;
        MASK_PAIR(offset+3u) = b.zw;
    }
}

void loadTerrainCorner(uint index, out uvec4 a, out uvec4 b) {
    uint base = primaryCorners();
    if (index < base) {
        a = terrainScratch.rows[TERRAIN_START + 2u*index];
        b = terrainScratch.rows[TERRAIN_START + 2u*index + 1u];
    } else {
        uint offset = 4u*(index-base);
        a = uvec4(MASK_PAIR(offset),MASK_PAIR(offset+1u));
        b = uvec4(MASK_PAIR(offset+2u),MASK_PAIR(offset+3u));
    }
}

#define TERRAIN_HEAD(h) terrainScratch.rows[TERRAIN_PAGES + ((h) >> 2u)][(h) & 3u]
uint terrainBucket(uint token) { return terrainHashMix(token) & (TERRAIN_BUCKETS - 1u); }

// Links are not consumed until the dispatch barrier after all shadow draws.
void stageTerrainCorner(uint token, uint corner, TerrainVertex v) {
    uint index = atomicAdd(terrainScratch.cornerCount, 1u);
    if (index >= cornerCapacity()) {
        atomicOr(primPool.captureLoss, SOURCE_STAGING_CORNERS);
        return;
    }
    uint bucket = terrainBucket(token);
    uint link = atomicExchange(TERRAIN_HEAD(bucket), index + 1u);
    storeTerrainCorner(index,
        uvec4(floatBitsToUint(v.position),token | (corner << 22u) | (v.flags << 24u)),
        uvec4(floatBitsToUint(v.uv),v.tintSky,link));
}

#endif
