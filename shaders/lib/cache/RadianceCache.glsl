#ifndef LIB_RADIANCE_CACHE_GLSL
#define LIB_RADIANCE_CACHE_GLSL

#include "/lib/cache/CacheIndex.glsl"
#include "/lib/sampling/SamplingMath.glsl"

// ============================================================================
// Luminolith SHaRC port (luminolith/shaders/cache.slang) on Lumithos' existing
// 4-way set-associative world-space surface hash cache:
//  - 262,144 slots, 4-way, 4-level camera-distance LOD, 6-face bucketing
//  - Stores incident irradiance / PI (phi) with stochastic-rounded accumulation
//  - Tangent-plane jitter, shared LOD transitions and coarse fallback
// ============================================================================

const uint  SHARC_MIN_SAMPLES     = SC_WARMUP_SAMPLES;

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

uint lumSharcReadSlot(uint slot, bool analyticSun, out vec3 outPhi) {
    outPhi = vec3(0.0);
    if (slot == SC_TOTAL_SLOTS) return 0u;
    uvec4 entry = SC_ENTRY(slot);
    outPhi = analyticSun ? lumSharcUnpackBounce(entry) : lumSharcUnpackPhi(entry);
    return scSampleCount(entry.y);
}

// The table stays immutable while the frame is being shaded. Read a key
// once even if the jitter lands back in the original cell. A reservation
// publishes work for the next update, never a new value in this query.
uint lumSharcReadLevel(vec3 p, vec3 ng, uint face, uint lod, vec3 jitter,
                       bool enqueue, bool analyticSun, out vec3 phi) {
    uint exactKey = scSurfaceKey(p, ng, face, lod);
    uint exactSlot = SC_TOTAL_SLOTS;
    if (enqueue) {
        uint emptyMask;
        exactSlot = scFindSlot(exactKey, emptyMask);
        bool first;
        uint slot = scReserve(exactKey, exactSlot, emptyMask, first);
        if (first) scQueueHit(p, ng, slot);
    }

    vec3 jp = p + jitter * scCellSize(lod);
    uint key = scSurfaceKey(jp, ng, face, lod);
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
        uint key = scSurfaceKey(p, ng, face, lod + 1u);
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

