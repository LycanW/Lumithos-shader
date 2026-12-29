#ifndef LIB_SURFACE_CACHE_STORAGE_GLSL
#define LIB_SURFACE_CACHE_STORAGE_GLSL

#include "/lib/Resources.glsl"

// Only the first reservation of a slot can publish a job. Thus the queue
// needs at most SC_TOTAL_SLOTS entries, even at higher render resolutions.
layout(std430, binding = 2) coherent buffer SurfaceCacheBuffer {
    uint requests[SC_TOTAL_SLOTS];
#ifdef TRACK2_RAY_ORDER
    // The guide and cache still need their own queues after prepare4.
    uint traceOrder[128 * 128];
#endif
    uint jobCount;
    uvec4 records[];
} scCache;

// ENTRY: key, count / frame, full RG, full B + non-solar B (half pairs).
// ACCUM: full RGB sums + count. SUN: direct sun sums + published non-solar RG.
// This keeps reads of the full irradiance (D1 and cache paths) at one record.
#define SC_ENTRY(slot) scCache.records[(slot)]
#define SC_ACCUM(slot) scCache.records[SC_TOTAL_SLOTS + (slot)]
#define SC_SUN(slot)   scCache.records[2u * SC_TOTAL_SLOTS + (slot)]
// The seed is the actual hit, including its geometric normal on non-cubic
// surfaces. Reconstructing a voxel face centre would move it across walls.
#define SC_JOB_HIT(i) scCache.records[3u * SC_TOTAL_SLOTS + 2u * (i)]
#define SC_JOB_NORMAL(i) scCache.records[3u * SC_TOTAL_SLOTS + 2u * (i) + 1u]

uint scReadKey(uint slot) { return SC_ENTRY(slot).x; }
uint scReadMeta(uint slot) { return SC_ENTRY(slot).y; }
void scClearEntry(uint slot) {
    SC_ENTRY(slot) = uvec4(0u);
    SC_SUN(slot) = uvec4(0u);
}

const uint SC_FRAME_MASK = 16383u;
uint scCurrFrame14() { return uint(frameCounter) & SC_FRAME_MASK; }
uint scFrameAge(uint meta) { return (scCurrFrame14() - (meta >> 10u)) & SC_FRAME_MASK; }
uint scPackMeta(uint samples, uint frame) {
    return min(samples, 1023u) | ((frame & SC_FRAME_MASK) << 10u);
}

#endif
