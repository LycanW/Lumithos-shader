#ifndef LIB_SURFACE_CACHE_STORAGE_GLSL
#define LIB_SURFACE_CACHE_STORAGE_GLSL


// Only the first reservation of a slot can publish a job. Thus the queue
// needs at most SC_TOTAL_SLOTS entries, even at higher render resolutions.
layout(std430, binding = 2) coherent buffer SurfaceCacheBuffer {
    uint jobCount;
    uvec4 records[];
} scCache;

// One four-way lookup reads a single vector of keys. A hit reads one
// payload, for both the complete signal and the non-solar signal. The
// three solar sums share the former key footprint with the key plane.
// The layout up to the queue still occupies 3 * SC_TOTAL_SLOTS vectors.
const uint SC_PLANE_VECTORS = SC_TOTAL_SLOTS / 4u;
#define SC_KEYS(bucket) scCache.records[(bucket)]
#define SC_KEY(slot)    SC_KEYS((slot) >> 2u)[(slot) & 3u]
// x = non-solar RG, y = count / last use, z = full RG, w = both blue channels.
#define SC_ENTRY(slot) scCache.records[SC_PLANE_VECTORS + (slot)]
#define SC_ACCUM(slot) scCache.records[SC_PLANE_VECTORS + SC_TOTAL_SLOTS + (slot)]
#define SC_SUN_CH(slot, c) scCache.records[(9u + (c)) * SC_PLANE_VECTORS + ((slot) >> 2u)][(slot) & 3u]
uvec3 scSunSum(uint slot) {
    return uvec3(SC_SUN_CH(slot, 0u), SC_SUN_CH(slot, 1u), SC_SUN_CH(slot, 2u));
}
void scClearSun(uint slot) {
    SC_SUN_CH(slot, 0u) = 0u;
    SC_SUN_CH(slot, 1u) = 0u;
    SC_SUN_CH(slot, 2u) = 0u;
}

// The seed is the actual hit, including its geometric normal on non-cubic
// surfaces. Reconstructing a voxel face centre would move it across walls.
#define SC_JOB_HIT(i) scCache.records[3u * SC_TOTAL_SLOTS + 2u * (i)]
#define SC_JOB_NORMAL(i) scCache.records[3u * SC_TOTAL_SLOTS + 2u * (i) + 1u]
// The reservation plane follows the five records per slot. Keep scalar
// atomics on the addressed uint; no read-modify-write of adjacent slots.
#define SC_REQUEST(slot) scCache.records[5u * SC_TOTAL_SLOTS + ((slot) >> 2u)][(slot) & 3u]

#ifdef TRACK2_RAY_ORDER
// One 128x128 permutation after the cache. Access one uint per lane,
// just as in the preceding request plane.
const uint SC_ORDER_BASE = 5u * SC_TOTAL_SLOTS + SC_TOTAL_SLOTS / 4u;
#define SC_TRACE_ORDER(i) scCache.records[SC_ORDER_BASE + ((i) >> 2u)][(i) & 3u]
#endif

uint scReadKey(uint slot) { return SC_KEY(slot); }
uint scReadMeta(uint slot) { return SC_ENTRY(slot).y; }
void scClearEntry(uint slot) {
    SC_ENTRY(slot) = uvec4(0u);
    SC_KEY(slot) = 0u;
    scClearSun(slot);
}

const uint SC_FRAME_MASK = 16383u;
uint scCurrFrame14() { return uint(frameCounter) & SC_FRAME_MASK; }
uint scFrameAge(uint meta) { return (scCurrFrame14() - (meta >> 10u)) & SC_FRAME_MASK; }
uint scPackMeta(uint samples, uint frame) {
    return min(samples, 1023u) | ((frame & SC_FRAME_MASK) << 10u);
}

void scResetJobs() { scCache.jobCount = 0u; }

void scResetSlot(uint slot) {
    scClearEntry(slot);
    SC_ACCUM(slot) = uvec4(0u);
    SC_REQUEST(slot) = 0u;
}

void scQueueHit(vec3 p, vec3 ng, uint slot) {
    uint job = atomicAdd(scCache.jobCount, 1u);
    SC_JOB_HIT(job) = uvec4(floatBitsToUint(p), slot);
    SC_JOB_NORMAL(job) = uvec4(floatBitsToUint(ng), 0u);
}

uint scJobCount() { return scCache.jobCount; }

uint scLoadJob(uint index, out vec3 p, out vec3 ng) {
    uvec4 hit = SC_JOB_HIT(index);
    p = uintBitsToFloat(hit.xyz);
    ng = uintBitsToFloat(SC_JOB_NORMAL(index).xyz);
    return hit.w;
}

uint scSampleCount(uint meta) { return meta & 1023u; }

uvec4 scPackEntry(vec3 bounce, uint meta, vec3 phi) {
    return uvec4(packHalf2x16(bounce.rg), meta, packHalf2x16(phi.rg),
                 packHalf2x16(vec2(phi.b, bounce.b)));
}

vec3 lumSharcUnpackPhi(uvec4 entry) {
    vec2 rg = unpackHalf2x16(entry.z);
    vec2 b0 = unpackHalf2x16(entry.w);
    return vec3(rg.x, rg.y, b0.x);
}

vec3 lumSharcUnpackBounce(uvec4 entry) {
    return vec3(unpackHalf2x16(entry.x), unpackHalf2x16(entry.w).y);
}

#endif
