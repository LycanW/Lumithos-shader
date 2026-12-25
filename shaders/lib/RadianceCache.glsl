#ifndef LIB_RADIANCE_CACHE_GLSL
#define LIB_RADIANCE_CACHE_GLSL

#include "/lib/SurfaceCacheStorage.glsl"
#include "/lib/SurfaceCacheKey.glsl"
#include "/lib/LumistralSamplingStorage.glsl"

// ============================================================================
// Luminolith SHaRC port (luminolith/shaders/cache.slang) on Lumithos' existing
// 4-way set-associative world-space surface hash cache:
//  - 262,144 slots, 4-way, 4-level camera-distance LOD, 6-face bucketing
//  - Stores incident irradiance / PI (phi) with stochastic-rounded accumulation
//  - Tangent-plane stochastic jitter, coarse-LOD fallback, cold-start fallback
// ============================================================================

const float SHARC_RAD_SCALE       = 16384.0;
const uint  SHARC_MIN_SAMPLES     = 8u;
const float SHARC_MAX_ACCUM_NEAR  = 256.0;
const float SHARC_MAX_ACCUM_MID   = 384.0;
const float SHARC_MAX_ACCUM_FAR   = 512.0;
const uint  SHARC_STALE_FRAMES    = 24u;
const uint  SHARC_TILE_SIZE       = 5u;
// Match Lumithos' original cache update: one bounce per sample, remaining
// multi-bounce energy bootstrapped from the previously resolved SHaRC table.
const uint  SHARC_UPDATE_BOUNCES  = 1u;

void scStoreSurface(uint slot, uint key, vec3 worldPos, vec3 normal) {
    ivec3 cell;
    uint face, lod;
    scUnpackKey(key, cell, face, lod);
    vec3 offset = worldPos - scCellCenter(cell, lod);
    scCache.surfaces[slot].x = packHalf2x16(offset.xy);
    scCache.surfaces[slot].y = packHalf2x16(vec2(offset.z, 0.0)) | (packNormal16(normal) << 16u);
}

vec3 scSurfaceOrigin(uint slot, vec3 center, out vec3 normal) {
    uint zn = scCache.surfaces[slot].y;
    normal = unpackNormal16(zn >> 16u);
    vec3 offset = vec3(unpackHalf2x16(scCache.surfaces[slot].x), unpackHalf2x16(zn & 65535u).x);
    return center + offset + normal * 0.003;
}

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
    for (uint i = 0u; i < SC_BUCKET_SIZE; ++i) {
        uint slot = base + i;
        uint stored = scReadKey(slot);
        if (stored == key) return slot;
        if (stored == 0u) emptyMask |= 1u << i;
    }
    return SC_TOTAL_SLOTS;
}

uint scFindSlot(uint key) {
    uint unused;
    return scFindSlot(key, unused);
}

uint scRequestSurface(uint key, vec3 worldPos, vec3 normal) {
    uint emptyMask;
    uint slot = scFindSlot(key, emptyMask);
    if (slot != SC_TOTAL_SLOTS) {
        if (scCache.requests[slot] != key) {
            uint prev = atomicCompSwap(scCache.requests[slot], 0u, key);
            if (prev == 0u || prev == key) scStoreSurface(slot, key, worldPos, normal);
        }
        return slot;
    }
    uint base = scHashBucket(key) * SC_BUCKET_SIZE;
    while (emptyMask != 0u) {
        slot = base + uint(findLSB(emptyMask));
        uint claimed = atomicCompSwap(scCache.requests[slot], 0u, key);
        if (claimed == 0u) scStoreSurface(slot, key, worldPos, normal);
        if (claimed == 0u || claimed == key) break;
        emptyMask &= emptyMask - 1u;
    }
    return SC_TOTAL_SLOTS;
}

vec3 lumSharcUnpackPhi(uvec4 entry) {
    vec2 rg = unpackHalf2x16(entry.z);
    vec2 b0 = unpackHalf2x16(entry.w);
    return vec3(rg.x, rg.y, b0.x);
}

uvec2 lumSharcPackPhi(vec3 phi) {
    vec3 c = clamp(phi, vec3(0.0), vec3(65000.0));
    return uvec2(packHalf2x16(c.xy), packHalf2x16(vec2(c.z, 0.0)));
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

bool lumSharcLookupExact(vec3 p, vec3 ng, uint lod, out vec3 outPhi, out uint outSamples) {
    uint face = scNormalToFace(ng);
    uint key = scPackKey(scWorldCell(p, ng, lod), face, lod);
    uint slot = scFindSlot(key);
    outPhi = vec3(0.0);
    outSamples = 0u;
    if (slot == SC_TOTAL_SLOTS) return false;
    uvec4 entry = scCache.entries[slot];
    outSamples = entry.y & 1023u;
    outPhi = lumSharcUnpackPhi(entry);
    return outSamples > 0u;
}

bool lumSharcQueryRobust(vec3 p, vec3 ng, float rayDist, inout uint rng, out vec3 outPhi) {
    uint lod = scSelectLod(p);
    float cs = scCellSize(lod);
    uint samples = 0u;

    if (rayDist >= cs * 0.5) {
        uint face = scNormalToFace(ng);
        vec3 N, T, B;
        scFaceBasis(face, N, T, B);
        vec2 j = (vec2(lumRand(rng), lumRand(rng)) - 0.5) * (cs * 0.65);
        vec3 jp = p + T * j.x + B * j.y;
        if (lumSharcLookupExact(jp, ng, lod, outPhi, samples) && samples >= SHARC_MIN_SAMPLES) return true;
    }
    if (lumSharcLookupExact(p, ng, lod, outPhi, samples) && samples >= SHARC_MIN_SAMPLES) return true;
    if (lod < 3u && rayDist >= scCellSize(lod + 1u)
        && lumSharcLookupExact(p, ng, lod + 1u, outPhi, samples) && samples >= SHARC_MIN_SAMPLES) return true;
    if (lumSharcLookupExact(p, ng, lod, outPhi, samples) && samples > 0u) return true;
    outPhi = vec3(0.0);
    return false;
}

bool lumSharcQuerySimple(vec3 p, vec3 ng, out vec3 outPhi) {
    uint lod = scSelectLod(p);
    uint samples = 0u;
    if (lumSharcLookupExact(p, ng, lod, outPhi, samples) && samples > 0u) return true;
    if (lod < 3u && lumSharcLookupExact(p, ng, lod + 1u, outPhi, samples) && samples > 0u) return true;
    if (lod > 0u && lumSharcLookupExact(p, ng, lod - 1u, outPhi, samples) && samples >= SHARC_MIN_SAMPLES) return true;
    outPhi = vec3(0.0);
    return false;
}

uint lumSharcFindOrAlloc(vec3 p, vec3 ng, uint lod) {
    uint face = scNormalToFace(ng);
    uint key = scPackKey(scWorldCell(p, ng, lod), face, lod);
    return scRequestSurface(key, p, ng);
}

void lumSharcDeposit(uint slot, vec3 phi, inout uint rng) {
    if (slot >= SC_TOTAL_SLOTS) return;
    vec3 c = clamp(phi, vec3(0.0), vec3(1024.0));
    vec3 jitter = vec3(lumRand(rng), lumRand(rng), lumRand(rng));
    uvec3 q = uvec3(floor(c * SHARC_RAD_SCALE + jitter));
    if (q.x > 0u) atomicAdd(scCache.accum[slot].x, q.x);
    if (q.y > 0u) atomicAdd(scCache.accum[slot].y, q.y);
    if (q.z > 0u) atomicAdd(scCache.accum[slot].z, q.z);
    atomicAdd(scCache.accum[slot].w, 1u);
}

// Resolve one slot's per-frame stochastic accumulation into the published table.
void lumSharcResolveSlot(uint slot) {
    if (slot >= SC_TOTAL_SLOTS) return;
    uvec4 acc = scCache.accum[slot];
    if (acc.w == 0u) {
        uint staleKey = scCache.requests[slot];
        if (staleKey == 0u && scReadKey(slot) != 0u && scFrameAge(scReadMeta(slot)) >= SHARC_STALE_FRAMES) {
            scClearEntry(slot);
        }
        return;
    }
    scCache.accum[slot] = uvec4(0u);
    uint frame = scCurrFrame14();
    uint key = scReadKey(slot);
    if (key == 0u) {
        key = scCache.requests[slot];
        if (key == 0u) return;
        scCache.entries[slot].x = key;
        scCache.entries[slot].y = scPackMeta(0u, frame, 0u);
        scCache.requests[slot] = 0u;
    }
    uint meta = scReadMeta(slot);
    uint oldSamples = meta & 1023u;
    uint lod = key >> 30u;
    float maxAccum = (lod == 0u) ? SHARC_MAX_ACCUM_NEAR : (lod == 1u ? SHARC_MAX_ACCUM_MID : SHARC_MAX_ACCUM_FAR);
    vec3 oldPhi = lumSharcUnpackPhi(scCache.entries[slot]);
    float nNew = float(acc.w);
    vec3 framePhi = vec3(acc.xyz) * (1.0 / (nNew * SHARC_RAD_SCALE));
    float nOld = float(oldSamples);
    float blend = (nOld < 0.5) ? 1.0 : (nNew / (nOld + nNew));
    vec3 nextPhi = mix(oldPhi, framePhi, blend);
    uint nextSamples = uint(min(nOld + nNew, maxAccum) + 0.5);
    uvec2 packedPhi = lumSharcPackPhi(nextPhi);
    uint nextMeta = (nextSamples & 1023u) | ((frame & SC_FRAME_MASK) << 10u);
    scCache.entries[slot] = uvec4(key, nextMeta, packedPhi.x, packedPhi.y);
}

// ---- Public API consumed by shading passes ----
void requestRadianceCache(vec3 worldPos, vec3 normal) {
    uint lod = scSelectLod(worldPos);
    uint face = scNormalToFace(normal);
    uint key = scPackKey(scWorldCell(worldPos, normal, lod), face, lod);
    scRequestSurface(key, worldPos, normal);
}

vec3 sampleRadianceCacheSmooth(vec3 worldPos, vec3 normal) {
    // Luminolith only exposes sharcQueryRobust (tangent-plane stochastic jitter +
    // exact/coarse LOD fallback); use it for smooth queries as well.
    uint rng = lumMixBits(floatBitsToUint(worldPos.x) ^
                          (floatBitsToUint(worldPos.y) * 0x9e3779b9u) ^
                          (floatBitsToUint(worldPos.z) * 0x85ebca6bu) ^
                          (uint(frameCounter) * 0xc2b2ae35u));
    vec3 phi;
    uint lod = scSelectLod(worldPos);
    float cs = scCellSize(lod);
    if (lumSharcQueryRobust(worldPos, normal, cs, rng, phi)) return phi;
    requestRadianceCache(worldPos, normal);
    return vec3(0.0);
}

vec3 sampleRadianceCacheStochastic(vec3 worldPos, vec3 normal, vec2 rand) {
    requestRadianceCache(worldPos, normal);
    uint rng = lumMixBits(floatBitsToUint(rand.x) ^ (floatBitsToUint(rand.y) * 0x9e3779b9u));
    vec3 phi;
    uint lod = scSelectLod(worldPos);
    float cs = scCellSize(lod);
    if (lumSharcQueryRobust(worldPos, normal, cs, rng, phi)) return phi;
    return vec3(0.0);
}

vec3 readRadianceCache(vec3 worldPos, vec3 normal) {
    return sampleRadianceCacheSmooth(worldPos, normal);
}

// Legacy vMF query is superseded by Plan B (LumistralGuide.glsl); retained as a
// surface-registration stub for callers that only request cache updates.
bool queryRCPathGuide(vec3 worldPos, vec3 normal, bool registerSurface, vec2 jitterRand,
                      out vec3 guideDir, out float guideKappa, out float guideProb) {
    guideDir = normal; guideKappa = 0.0; guideProb = 0.0;
    if (registerSurface) requestRadianceCache(worldPos, normal);
    return false;
}

#endif

