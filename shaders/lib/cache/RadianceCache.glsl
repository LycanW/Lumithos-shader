#ifndef LIB_RADIANCE_CACHE_GLSL
#define LIB_RADIANCE_CACHE_GLSL

#include "/lib/cache/SurfaceCacheStorage.glsl"
#include "/lib/cache/SurfaceCacheKey.glsl"
#include "/lib/sampling/SamplingMath.glsl"

// ============================================================================
// Luminolith SHaRC port (luminolith/shaders/cache.slang) on Lumithos' existing
// 4-way set-associative world-space surface hash cache:
//  - 262,144 slots, 4-way, 4-level camera-distance LOD, 6-face bucketing
//  - Stores incident irradiance / PI (phi) with stochastic-rounded accumulation
//  - Tangent-plane jitter, shared LOD transitions and coarse fallback
// ============================================================================

const float SHARC_RAD_SCALE       = 16384.0;
const uint  SHARC_MIN_SAMPLES     = SC_WARMUP_SAMPLES;
const float SHARC_MAX_ACCUM_NEAR  = 256.0;
const float SHARC_MAX_ACCUM_MID   = 384.0;
const float SHARC_MAX_ACCUM_FAR   = 512.0;
const uint  SHARC_TILE_SIZE       = 5u;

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

vec3 lumSharcUnpackPhi(uvec4 entry) {
    vec2 rg = unpackHalf2x16(entry.z);
    vec2 b0 = unpackHalf2x16(entry.w);
    return vec3(rg.x, rg.y, b0.x);
}

vec3 lumSharcUnpackBounce(uvec4 entry) {
    return vec3(unpackHalf2x16(entry.x), unpackHalf2x16(entry.w).y);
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
    return scPackKey(scWorldCell(p, ng, lod), voxelFaceIndex(ng, true), lod);
}

uint lumSharcReadSlot(uint slot, bool analyticSun, out vec3 outPhi) {
    outPhi = vec3(0.0);
    if (slot == SC_TOTAL_SLOTS) return 0u;
    uvec4 entry = SC_ENTRY(slot);
    outPhi = analyticSun ? lumSharcUnpackBounce(entry) : lumSharcUnpackPhi(entry);
    return entry.y & 1023u;
}

// The table stays immutable while the frame is being shaded. Read a key
// once even if the jitter lands back in the original cell. A reservation
// publishes work for the next update, never a new value in this query.
uint lumSharcReadLevel(vec3 p, vec3 ng, uint face, uint lod, vec3 jitter,
                       bool enqueue, bool analyticSun, out vec3 phi) {
    uint exactKey = scPackKey(scWorldCell(p, ng, lod), face, lod);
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

    vec3 jp = p + jitter * scCellSize(lod);
    uint key = scPackKey(scWorldCell(jp, ng, lod), face, lod);
    if (key != exactKey) {
        uint samples = lumSharcReadSlot(scFindSlot(key), analyticSun, phi);
        if (samples >= SHARC_MIN_SAMPLES) return samples;
    }
    if (!enqueue) exactSlot = scFindSlot(exactKey);
    return lumSharcReadSlot(exactSlot, analyticSun, phi);
}

bool lumSharcQuery(vec3 p, vec3 ng, uint lod, bool jitter, bool allowCoarser,
                   inout uint rng, bool enqueue, bool analyticSun, out vec3 phi) {
    uint face = voxelFaceIndex(ng, true);
    vec3 offset = vec3(0.0);
    if (jitter) {
        vec3 T, B;
        voxelSamplingAxes(face, true, T, B);
        vec2 j = (vec2(lumRand(rng), lumRand(rng)) - 0.5) * 0.65;
        offset = T * j.x + B * j.y;
    }
    uint samples = lumSharcReadLevel(p, ng, face, lod, offset, enqueue, analyticSun, phi);

    // Both levels use the same subcell offset. Only the selected level
    // requests a path. A missing history must never darken a valid one.
    float gap;
    uint neighbor = scNeighborLod(p, lod, gap);
    if (neighbor != lod && (gap < SC_LOD_BLEND_CELLS || samples < SHARC_MIN_SAMPLES)) {
        vec3 other;
        uint count = lumSharcReadLevel(p, ng, face, neighbor, offset, false, analyticSun, other);
        if (count >= SHARC_MIN_SAMPLES) {
            float weight = smoothstep(-SC_LOD_BLEND_CELLS, SC_LOD_BLEND_CELLS, -gap);
            phi = samples >= SHARC_MIN_SAMPLES ? mix(phi, other, weight) : other;
            return true;
        }
    }
    if (samples >= SHARC_MIN_SAMPLES) return true;
    if (allowCoarser && lod < 3u && neighbor != lod + 1u) {
        uint key = scPackKey(scWorldCell(p, ng, lod + 1u), face, lod + 1u);
        vec3 coarse;
        if (lumSharcReadSlot(scFindSlot(key), analyticSun, coarse) >= SHARC_MIN_SAMPLES) {
            phi = coarse;
            return true;
        }
    }
    return samples > 0u;
}

bool lumSharcQuerySurface(vec3 p, vec3 ng, float rayDist, inout uint rng, out vec3 outPhi) {
    uint lod = scSelectLod(p);
    float cs = scCellSize(lod);
    return lumSharcQuery(p, ng, lod, rayDist >= cs * 0.5, rayDist >= cs * 2.0, rng, true, false, outPhi);
}

uint lumSharcFindOrAlloc(vec3 p, vec3 ng, uint lod) {
    uint key = scSurfaceKey(p, ng, lod);
    uint emptyMask;
    uint slot = scFindSlot(key, emptyMask);
    bool first;
    return scReserve(key, slot, emptyMask, first);
}

void lumSharcAccumulate(uint slot, uvec3 q, uvec3 sun) {
    if (any(notEqual(sun, uvec3(0u)))) {
        atomicAdd(SC_SUN_CH(slot, 0u), sun.x);
        atomicAdd(SC_SUN_CH(slot, 1u), sun.y);
        atomicAdd(SC_SUN_CH(slot, 2u), sun.z);
    }
    if (q.x > 0u) atomicAdd(SC_ACCUM(slot).x, q.x);
    if (q.y > 0u) atomicAdd(SC_ACCUM(slot).y, q.y);
    if (q.z > 0u) atomicAdd(SC_ACCUM(slot).z, q.z);
    atomicAdd(SC_ACCUM(slot).w, 1u);
}

// Quantize one path once. Both histories receive the same sample, including
// the same rounding of direct sunlight, bounded by the full signal.
void lumSharcDeposit(uint slot, uint neighborSlot, vec3 phi, vec3 localSun, inout uint rng) {
    vec3 c = clamp(phi, vec3(0.0), vec3(1024.0));
    vec3 jitter = vec3(lumRand(rng), lumRand(rng), lumRand(rng));
    uvec3 q = uvec3(floor(c * SHARC_RAD_SCALE + jitter));
    uvec3 sun = uvec3(floor(clamp(localSun, vec3(0.0), c) * SHARC_RAD_SCALE + jitter));
    lumSharcAccumulate(slot, q, sun);
    if (neighborSlot != SC_TOTAL_SLOTS) lumSharcAccumulate(neighborSlot, q, sun);
}

// Only prepare4 publishes. The preceding frame can register a surface and
// deposit into its slot from any workgroup without racing a concurrent clear.
void lumSharcResolveSlot(uint slot) {
    if (slot >= SC_TOTAL_SLOTS) return;
    uint requested = SC_REQUEST(slot);
    uvec4 acc = SC_ACCUM(slot);
    uint key = scReadKey(slot);
    if (requested != 0u) SC_REQUEST(slot) = 0u;

    if (acc.w == 0u) {
        // The update pass subsamples requests. A live surface can be
        // visible for many frames without winning a refresh. Count only
        // deposits as samples, and only inactivity towards eviction.
        if (key != 0u) {
            uint meta = scReadMeta(slot);
            if (requested == key) SC_ENTRY(slot).y = scPackMeta(meta & 1023u, scCurrFrame14());
            else if (scFrameAge(meta) >= SC_STALE_FRAMES) scClearEntry(slot);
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
    uvec3 sun = scSunSum(slot);
    float nNew = float(acc.w);
    float scale = 1.0 / (nNew * SHARC_RAD_SCALE);
    vec3 framePhi = vec3(acc.xyz) * scale;
    vec3 frameBounce = vec3(acc.xyz - sun.xyz) * scale;
    float nOld = float(oldSamples);
    float blend = (nOld < 0.5) ? 1.0 : (nNew / (nOld + nNew));
    vec3 nextPhi = mix(lumSharcUnpackPhi(previous), framePhi, blend);
    vec3 nextBounce = mix(lumSharcUnpackBounce(previous), frameBounce, blend);
    // One variate keeps equal colors and equal direct/bounce channels equal.
    uint dither = lumMixBits(key ^ (uint(frameCounter) * 0x9e3779b9u)) >> 19u;
    nextPhi = lumSharcRoundHalf(nextPhi, dither);
    nextBounce = lumSharcRoundHalf(nextBounce, dither);
    uint nextSamples = uint(min(nOld + nNew, maxAccum) + 0.5);
    uint nextMeta = scPackMeta(nextSamples, scCurrFrame14());
    SC_KEY(slot) = key;
    SC_ENTRY(slot) = uvec4(packHalf2x16(nextBounce.rg), nextMeta, packHalf2x16(nextPhi.rg), packHalf2x16(vec2(nextPhi.b, nextBounce.b)));
    scClearSun(slot);
}

// A smooth lookup uses a position seed. A rough reflection uses its noise
// sample instead. The table lookup, LOD fallback and reservation are shared.
uint sharcPositionSeed(vec3 p) {
    return lumMixBits(floatBitsToUint(p.x) ^ (floatBitsToUint(p.y) * 0x9e3779b9u)
                    ^ (floatBitsToUint(p.z) * 0x85ebca6bu) ^ (uint(frameCounter) * 0xc2b2ae35u));
}

uint sharcNoiseSeed(vec2 noise) {
    return lumMixBits(floatBitsToUint(noise.x) ^ (floatBitsToUint(noise.y) * 0x9e3779b9u));
}

vec3 sampleSurfaceCache(vec3 p, vec3 normal, uint seed, bool enqueue, bool analyticSun) {
    vec3 phi;
    lumSharcQuery(p, normal, scSelectLod(p), true, false, seed, enqueue, analyticSun, phi);
    return phi;
}

vec3 readRadianceCache(vec3 p, vec3 normal) {
    return sampleSurfaceCache(p, normal, sharcPositionSeed(p), false, false);
}

#endif

