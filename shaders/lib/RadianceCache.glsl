#ifndef LIB_RADIANCE_CACHE_GLSL
#define LIB_RADIANCE_CACHE_GLSL

#include "/lib/SurfaceCacheStorage.glsl"
#include "/lib/SurfaceCacheKey.glsl"
#include "/lib/LumistralCommon.glsl"

// ============================================================================
// Luminolith SHaRC port (luminolith/shaders/cache.slang) on Lumithos' existing
// 4-way set-associative world-space surface hash cache:
//  - 262,144 slots, 4-way, 4-level camera-distance LOD, 6-face bucketing
//  - Stores incident irradiance / PI (phi) with stochastic-rounded accumulation
//  - Tangent-plane stochastic jitter, coarse-LOD fallback, cold-start fallback
// ============================================================================

const float SHARC_RAD_SCALE       = 16384.0;
const uint  SHARC_MIN_SAMPLES     = SC_WARMUP_SAMPLES;
const float SHARC_MAX_ACCUM_NEAR  = 256.0;
const float SHARC_MAX_ACCUM_MID   = 384.0;
const float SHARC_MAX_ACCUM_FAR   = 512.0;
const uint  SHARC_TILE_SIZE       = 5u;
// Match Lumithos' original cache update: one bounce per sample, remaining
// multi-bounce energy bootstrapped from the previously resolved SHaRC table.
const uint  SHARC_UPDATE_BOUNCES  = 1u;

uint scHashBucket(uint key) {
    uint h = key * 0x9E3779B9u;
    h ^= h >> 16u;
    h *= 0x45D9F3Bu;
    h ^= h >> 16u;
    return h & (SC_NUM_BUCKETS - 1u);
}

uint scFindSlot(uint key, out uint emptyMask) {
    uint base = scHashBucket(key) * SC_BUCKET_SIZE;
    emptyMask = 0u;
    uint result = SC_TOTAL_SLOTS;
    for (uint i = 0u; i < SC_BUCKET_SIZE; ++i) {
        uint stored = scReadKey(base + i);
        if (stored == key) result = min(result, base + i);
        if (stored == 0u) emptyMask |= 1u << i;
    }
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
        if (scCache.requests[slot] == 0u)
            first = atomicCompSwap(scCache.requests[slot], 0u, key) == 0u;
        return slot;
    }
    uint base = scHashBucket(key) * SC_BUCKET_SIZE;
    while (emptyMask != 0u) {
        slot = base + uint(findLSB(emptyMask));
        uint claimed = scCache.requests[slot];
        if (claimed == 0u) {
            claimed = atomicCompSwap(scCache.requests[slot], 0u, key);
            first = claimed == 0u;
        }
        if (first || claimed == key) return slot;
        emptyMask &= emptyMask - 1u;
    }
    return SC_TOTAL_SLOTS;
}

vec3 lumSharcUnpackPhi(uvec4 entry) {
    vec2 rg = unpackHalf2x16(entry.z);
    vec2 b0 = unpackHalf2x16(entry.w);
    return vec3(rg.x, rg.y, b0.x);
}

vec3 lumSharcUnpackBounce(uvec4 entry, uint packedRG) {
    return vec3(unpackHalf2x16(packedRG), unpackHalf2x16(entry.w).y);
}

// A long history can move by less than one half-float step per publication.
// Randomize the 13 discarded significand bits before packing. Shifting the
// subnormal interval up by 2^-14 gives it the correct constant step of 2^-24.
vec3 lumSharcRoundHalf(vec3 signal, uint dither) {
    const vec3 minNormal = vec3(1.0 / 16384.0);
    vec3 offset = mix(vec3(0.0), minNormal, lessThan(signal, minNormal));
    uvec3 bits = floatBitsToUint(signal + offset);
    return uintBitsToFloat((bits + dither) & 0xffffe000u) - offset;
}

// Conservative hemispherical directional albedo matching Luminolith PBR BRDF.
vec3 lumSharcSurfaceAlbedo(LumSurface s, float nv) {
    vec4 c0 = vec4(-1.0, -0.0275, -0.572,  0.022);
    vec4 c1 = vec4( 1.0,  0.0425,  1.040, -0.040);
    vec4 r = s.rough * c0 + c1;
    float omv = saturate(1.0 - nv);
    float omv3 = omv * omv * omv;
    float a004 = min(r.x * r.x, omv3 * omv3) * r.x + r.y;
    vec2 ab = clamp(vec2(-1.04, 1.04) * a004 + r.zw, vec2(0.0), vec2(1.0));
    vec3 envF = s.f0 * ab.x + vec3(ab.y);
    vec3 diff = (1.0 - s.metal) * s.albedo * max(vec3(0.0), vec3(1.0) - envF);
    return diff + envF;
}

uint scSurfaceKey(vec3 p, vec3 ng, uint lod) {
    return scPackKey(scWorldCell(p, ng, lod), scNormalToFace(ng), lod);
}

bool lumSharcReadSlot(uint slot, bool analyticSun, out vec3 outPhi, out uint outSamples) {
    outPhi = vec3(0.0);
    outSamples = 0u;
    if (slot == SC_TOTAL_SLOTS) return false;
    uvec4 entry = SC_ENTRY(slot);
    outSamples = entry.y & 1023u;
    outPhi = analyticSun ? lumSharcUnpackBounce(entry, SC_SUN(slot).w) : lumSharcUnpackPhi(entry);
    return outSamples > 0u;
}

bool lumSharcLookupExact(vec3 p, vec3 ng, uint lod, bool analyticSun, out vec3 outPhi, out uint outSamples) {
    return lumSharcReadSlot(scFindSlot(scSurfaceKey(p, ng, lod)), analyticSun, outPhi, outSamples);
}

// D1 and D2 produce seeds. A continuation traced by composite must only
// read the previous publication and cannot append to the queue it consumes.
bool lumSharcQuery(vec3 p, vec3 ng, float rayDist, inout uint rng, bool enqueue, bool analyticSun, out vec3 outPhi) {
    uint lod = scSelectLod(p);
    float cs = scCellSize(lod);
    uint samples = 0u;
    uint exactKey = scSurfaceKey(p, ng, lod);
    uint exactSlot = SC_TOTAL_SLOTS;
    if (enqueue) {
        uint emptyMask;
        exactSlot = scFindSlot(exactKey, emptyMask);
        bool first;
        uint slot = scReserve(exactKey, exactSlot, emptyMask, first);
        if (first) {
            uint job = atomicAdd(scCache.jobCount, 1u);
            SC_JOB_HIT(job) = uvec4(floatBitsToUint(p), slot);
            SC_JOB_NORMAL(job) = uvec4(floatBitsToUint(ng), 0u);
        }
    }

    if (rayDist >= cs * 0.5) {
        uint face = scNormalToFace(ng);
        vec3 N, T, B;
        scFaceBasis(face, N, T, B);
        vec2 j = (vec2(lumRand(rng), lumRand(rng)) - 0.5) * (cs * 0.65);
        vec3 jp = p + T * j.x + B * j.y;
        if (lumSharcLookupExact(jp, ng, lod, analyticSun, outPhi, samples) && samples >= SHARC_MIN_SAMPLES) return true;
    }
    if (!enqueue) exactSlot = scFindSlot(exactKey);
    vec3 exactPhi;
    uint exactSamples;
    lumSharcReadSlot(exactSlot, analyticSun, exactPhi, exactSamples);
    if (exactSamples >= SHARC_MIN_SAMPLES) {
        outPhi = exactPhi;
        return true;
    }
    if (lod < 3u && rayDist >= scCellSize(lod + 1u)
        && lumSharcLookupExact(p, ng, lod + 1u, analyticSun, outPhi, samples) && samples >= SHARC_MIN_SAMPLES) return true;
    outPhi = exactPhi;
    return exactSamples > 0u;
}

bool lumSharcQueryRobust(vec3 p, vec3 ng, float rayDist, inout uint rng, out vec3 outPhi) {
    return lumSharcQuery(p, ng, rayDist, rng, false, false, outPhi);
}

bool lumSharcQuerySurface(vec3 p, vec3 ng, float rayDist, inout uint rng, out vec3 outPhi) {
    return lumSharcQuery(p, ng, rayDist, rng, true, false, outPhi);
}

bool lumSharcQuerySimple(vec3 p, vec3 ng, out vec3 outPhi) {
    uint lod = scSelectLod(p);
    uint samples = 0u;
    if (lumSharcLookupExact(p, ng, lod, false, outPhi, samples) && samples > 0u) return true;
    if (lod < 3u && lumSharcLookupExact(p, ng, lod + 1u, false, outPhi, samples) && samples > 0u) return true;
    if (lod > 0u && lumSharcLookupExact(p, ng, lod - 1u, false, outPhi, samples) && samples >= SHARC_MIN_SAMPLES) return true;
    outPhi = vec3(0.0);
    return false;
}

uint lumSharcFindOrAlloc(vec3 p, vec3 ng, uint lod) {
    uint key = scSurfaceKey(p, ng, lod);
    uint emptyMask;
    uint slot = scFindSlot(key, emptyMask);
    bool first;
    return scReserve(key, slot, emptyMask, first);
}

void lumSharcDeposit(uint slot, vec3 phi, vec3 localSun, inout uint rng) {
    if (slot >= SC_TOTAL_SLOTS) return;
    vec3 c = clamp(phi, vec3(0.0), vec3(1024.0));
    vec3 jitter = vec3(lumRand(rng), lumRand(rng), lumRand(rng));
    uvec3 q = uvec3(floor(c * SHARC_RAD_SCALE + jitter));
    if (maxOf(localSun) > 0.0) {
        // Share the rounding variate with the full signal. Each channel's
        // direct component is then bounded by its total, even at the clamp.
        uvec3 sun = uvec3(floor(clamp(localSun, vec3(0.0), c) * SHARC_RAD_SCALE + jitter));
        atomicAdd(SC_SUN(slot).x, sun.x);
        atomicAdd(SC_SUN(slot).y, sun.y);
        atomicAdd(SC_SUN(slot).z, sun.z);
    }
    if (q.x > 0u) atomicAdd(SC_ACCUM(slot).x, q.x);
    if (q.y > 0u) atomicAdd(SC_ACCUM(slot).y, q.y);
    if (q.z > 0u) atomicAdd(SC_ACCUM(slot).z, q.z);
    atomicAdd(SC_ACCUM(slot).w, 1u);
}

// Only prepare4 publishes. The preceding frame can register a surface and
// deposit into its slot from any workgroup without racing a concurrent clear.
void lumSharcResolveSlot(uint slot) {
    if (slot >= SC_TOTAL_SLOTS) return;
    uint requested = scCache.requests[slot];
    uvec4 acc = SC_ACCUM(slot);
    uint key = scReadKey(slot);
    if (requested != 0u) scCache.requests[slot] = 0u;

    if (acc.w == 0u) {
        // A reservation is not a radiance sample. Only a real deposit
        // publishes a key or advances the timestamp of a live entry.
        if (key != 0u && scFrameAge(scReadMeta(slot)) >= SC_STALE_FRAMES) {
            scClearEntry(slot);
        }
        return;
    }

    SC_ACCUM(slot) = uvec4(0u);
    if (key == 0u) key = requested;
    if (key == 0u) return;
    uint meta = scReadMeta(slot);
    uint oldSamples = meta & 1023u;
    uint lod = key >> 30u;
    float maxAccum = (lod == 0u) ? SHARC_MAX_ACCUM_NEAR : (lod == 1u ? SHARC_MAX_ACCUM_MID : SHARC_MAX_ACCUM_FAR);
    uvec4 previous = SC_ENTRY(slot);
    uvec4 sun = SC_SUN(slot);
    float nNew = float(acc.w);
    float scale = 1.0 / (nNew * SHARC_RAD_SCALE);
    vec3 framePhi = vec3(acc.xyz) * scale;
    vec3 frameBounce = vec3(acc.xyz - sun.xyz) * scale;
    float nOld = float(oldSamples);
    float blend = (nOld < 0.5) ? 1.0 : (nNew / (nOld + nNew));
    vec3 nextPhi = mix(lumSharcUnpackPhi(previous), framePhi, blend);
    vec3 nextBounce = mix(lumSharcUnpackBounce(previous, sun.w), frameBounce, blend);
    // One variate keeps equal colors and equal direct/bounce channels equal.
    uint dither = lumMixBits(key ^ (uint(frameCounter) * 0x9e3779b9u)) >> 19u;
    nextPhi = lumSharcRoundHalf(nextPhi, dither);
    nextBounce = lumSharcRoundHalf(nextBounce, dither);
    uint nextSamples = uint(min(nOld + nNew, maxAccum) + 0.5);
    uint nextMeta = scPackMeta(nextSamples, scCurrFrame14());
    SC_ENTRY(slot) = uvec4(key, nextMeta, packHalf2x16(nextPhi.rg), packHalf2x16(vec2(nextPhi.b, nextBounce.b)));
    SC_SUN(slot) = uvec4(0u, 0u, 0u, packHalf2x16(nextBounce.rg));
}

// ---- Public API consumed by shading passes ----
vec3 lumSharcSmooth(vec3 worldPos, vec3 normal, bool enqueue, bool analyticSun) {
    uint rng = lumMixBits(floatBitsToUint(worldPos.x) ^
                          (floatBitsToUint(worldPos.y) * 0x9e3779b9u) ^
                          (floatBitsToUint(worldPos.z) * 0x85ebca6bu) ^
                          (uint(frameCounter) * 0xc2b2ae35u));
    vec3 phi;
    uint lod = scSelectLod(worldPos);
    float cs = scCellSize(lod);
    lumSharcQuery(worldPos, normal, cs, rng, enqueue, analyticSun, phi);
    return phi;
}

// Secondary surface lighting already evaluates the directional light at the
// precise hit. Both filters must return only what remains of the irradiance.
vec3 sampleBounceCacheSmooth(vec3 worldPos, vec3 normal) {
    return lumSharcSmooth(worldPos, normal, true, true);
}

vec3 sampleBounceCacheStochastic(vec3 worldPos, vec3 normal, vec2 rand) {
    uint rng = lumMixBits(floatBitsToUint(rand.x) ^ (floatBitsToUint(rand.y) * 0x9e3779b9u));
    vec3 phi;
    uint lod = scSelectLod(worldPos);
    float cs = scCellSize(lod);
    lumSharcQuery(worldPos, normal, cs, rng, true, true, phi);
    return phi;
}

vec3 readBounceCache(vec3 worldPos, vec3 normal) {
    return lumSharcSmooth(worldPos, normal, false, true);
}

vec3 readRadianceCache(vec3 worldPos, vec3 normal) {
    return lumSharcSmooth(worldPos, normal, false, false);
}

#endif

