#ifndef LIB_SURFACE_CACHE_STORAGE_GLSL
#define LIB_SURFACE_CACHE_STORAGE_GLSL

#include "/lib/Resources.glsl"

// ---- World-Space 4-Way Set-Associative Surface Hash Cache (16 bytes/entry, 64B cache-line buckets!) ----
// key:  cell.x(9b) | cell.y(9b) | cell.z(9b) | (faceIdx+1)(3b: 1..6, 0=empty) | lod(2b: 0..3)
// meta: accum(10b) | lastUsedFrame(14b) | guideU(4b) | guideV(4b)
// rad:  packHalf2x16(irradiance.rg), packHalf2x16(vec2(irradiance.b, guideConcentration))
const uint SC_PAIR_COUNT = SC_TOTAL_SLOTS / 2u;
const uint SC_FRAME_MASK = 16383u;

// std430 offsets in bytes for 262144 slots: 0, 4194304, 5242880, 5767168.
// prepare3 stages metadata and RG in the two request words of each pair.
// prepare4 consumes them before screen and translucent passes may request slots.
// composite resolves requests before the next frame selects update pairs.
layout(std430, binding = 2) coherent buffer SurfaceCacheBuffer {
    uvec4 entries[SC_TOTAL_SLOTS]; // key, metadata, packed RG, packed B and concentration
    uvec4 accum[SC_TOTAL_SLOTS];   // Luminolith SHaRC per-frame stochastic accumulation
    uint requests[SC_TOTAL_SLOTS];
    uint stagedBlueRho[SC_PAIR_COUNT];
    uvec2 surfaces[SC_TOTAL_SLOTS];
    // One ticket per eligible pair, in arbitrary order. Count reset in begin.
    uint updateCount;
    uint updatePairs[SC_PAIR_COUNT];
} scCache;

uint scReadKey(uint slot) { return scCache.entries[slot].x; }
uint scReadMeta(uint slot) { return scCache.entries[slot].y; }
uvec2 scReadRad(uint slot) { return scCache.entries[slot].zw; }
void scWriteMeta(uint slot, uint meta) { scCache.entries[slot].y = meta; }
void scClearEntry(uint slot) {
    scCache.entries[slot] = uvec4(0u);
}

uint scCurrFrame14() { return uint(frameCounter) & SC_FRAME_MASK; }
uint scLastFrame(uint meta) { return (meta >> 10u) & SC_FRAME_MASK; }
uint scFrameAge(uint meta) { return (scCurrFrame14() - scLastFrame(meta)) & SC_FRAME_MASK; }
uint scPackMeta(uint accum, uint frame14, uint guideUV8) {
    return min(accum, 1023u) | ((frame14 & SC_FRAME_MASK) << 10u) | ((guideUV8 & 255u) << 24u);
}

// Both the lattice filter and the per-patch sample sequence use this period.
// New entries refresh every two frames, mature entries every 4/8/16/16 frames.
uint scUpdatePeriodShift(uint accum, uint lod) {
    return accum < SC_WARMUP_SAMPLES ? 1u : 2u + min(lod, 2u);
}

// Low ways fill first. Give each half of the hashed table opposite parity
// so dense and sparse work stays in large contiguous runs.
// Both tracing and publication must select the same slot.
uint scUpdateSlot(uint pair) {
    uint phase = pair / (SC_PAIR_COUNT / 2u);
    return pair * 2u + ((uint(frameCounter) & 1u) ^ phase);
}

void scStageLighting(uint pair, uint meta, uvec2 rad) {
    scCache.requests[pair * 2u] = meta;
    scCache.requests[pair * 2u + 1u] = rad.x;
    scCache.stagedBlueRho[pair] = rad.y;
}

void scPublishLighting(uint pair) {
    uint even = pair * 2u;
    uint meta = scCache.requests[even];
    if (meta == 0u) return; // Completed samples always have positive accumulation.
    uint slot = scUpdateSlot(pair);
    scWriteMeta(slot, meta);
    scCache.entries[slot].zw = uvec2(scCache.requests[even + 1u], scCache.stagedBlueRho[pair]);
    scCache.requests[even] = 0u;
    scCache.requests[even + 1u] = 0u;
}

#endif
