#ifndef LUMI_CACHE_WRITE_GLSL
#define LUMI_CACHE_WRITE_GLSL

#include "/lib/cache/CacheIndex.glsl"
#include "/lib/sampling/SamplingMath.glsl"

const float SHARC_RAD_SCALE       = 16384.0;
const float SHARC_MAX_ACCUM_NEAR  = 256.0;
const float SHARC_MAX_ACCUM_MID   = 384.0;
const float SHARC_MAX_ACCUM_FAR   = 512.0;

// A long history can move by less than one half-float step per publication.
// Randomize the 13 discarded significand bits before packing. Shifting the
// subnormal interval up by 2^-14 gives it the correct constant step of 2^-24.
vec3 lumSharcRoundHalf(vec3 signal, uint dither) {
    const vec3 minNormal = vec3(1.0 / 16384.0);
    vec3 offset = mix(vec3(0.0), minNormal, lessThan(signal, minNormal));
    uvec3 bits = floatBitsToUint(signal + offset);
    return uintBitsToFloat((bits + dither) & 0xffffe000u) - offset;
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
            if (requested == key) SC_ENTRY(slot).y = scPackMeta(scSampleCount(meta), scCurrFrame14());
            else if (scFrameAge(meta) >= SC_STALE_FRAMES) scClearEntry(slot);
        }
        return;
    }

    SC_ACCUM(slot) = uvec4(0u);
    if (key == 0u) key = requested;
    if (key == 0u) return;
    uint meta = scReadMeta(slot);
    uint oldSamples = scSampleCount(meta);
    uint lod = scKeyLod(key);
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
    SC_ENTRY(slot) = scPackEntry(nextBounce, nextMeta, nextPhi);
    scClearSun(slot);
}

#endif
