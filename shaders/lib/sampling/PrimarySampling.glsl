#ifndef LIB_PRIMARY_SAMPLING_GLSL
#define LIB_PRIMARY_SAMPLING_GLSL

#include "/lib/history/GuideLayout.glsl"
#include "/lib/sampling/DiffuseSampling.glsl"
#include "/lib/sampling/SamplingStorage.glsl"
#include "/lib/sampling/SamplingMath.glsl"

uint primarySeed(ivec2 px, uint frame) {
    return lumMixBits(uint(px.x) + uint(px.y) * 65536u) ^ lumMixBits(frame * LUM_RNG_STEP + 17u);
}

uint primaryGuideColumn(uint row, uint phase) {
    return (phase - 2u * row) & 3u;
}

bool trainsPrimaryGuide(ivec2 px, uint frame) {
    return (uint(px.x) & 3u) == primaryGuideColumn(uint(px.y), 0u - frame);
}

// The producer publishes the same proposal identity for both lobes.
// Each lobe has its own incident signal and probability in a full-precision tile.
struct PrimaryLight {
    vec3 radiance;
    float probability;
};

vec4 packPrimaryLight(vec3 radiance, float probability) {
    return vec4(radiance, probability);
}

PrimaryLight unpackPrimaryLight(vec4 value) {
    return PrimaryLight(value.rgb, value.a);
}

#ifdef LUM_SHARED_CONNECTION
// The glossy lobe borrows only this frame's guide until reconstruction.
ivec2 primaryGlossPixel(ivec2 px, int frame) {
    return px + prevGuideOffset(frame);
}
#endif

// Scratch is RGBA16F. Store exact integers <= 2047. The grid has 14-bit
// slot IDs and at most 64 lights. The guide sentinel is the first unused ID.
// The two radiances and their actual probabilities stay in RGBA32F.
struct PrimarySample {
    uint slot;
    uint count;
    uint guide;
    uint draws;
};

vec4 packPrimarySample(uint slot, uint count, uint guide, uint rngDelta) {
    uint pg = min(guide, LUM_PG_SLOTS);
    // The selection test, alias and surface UV consume 0..4 random draws.
    // LUM_RNG_STEP is 1 mod 8, so the low three bits give the advance.
    uint draws = rngDelta & 7u;
    return vec4(slot & 1023u, (slot >> 10u) | (count << 4u),
                pg & 255u, (pg >> 8u) | (draws << 8u));
}

PrimarySample unpackPrimarySample(vec4 value) {
    uvec4 data = uvec4(value);
    uint pg = data.z | ((data.w & 255u) << 8u);
    return PrimarySample(data.x | ((data.y & 15u) << 10u), data.y >> 4u,
                         pg == LUM_PG_SLOTS ? 0xffffffffu : pg, data.w >> 8u);
}

#endif
