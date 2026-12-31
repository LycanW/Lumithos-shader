#ifndef LUMI_LIGHT_PAGE_GLSL
#define LUMI_LIGHT_PAGE_GLSL

#include "/lib/lighting/EmitterIndex.glsl"
#include "/lib/sampling/SamplingStorage.glsl"

const uint LUM_INVALID_EMITTER = 0xffffffffu;

float lumEmitterFlux(uint rawIdx) {
    // Prepare2 stores surfaceEmission() flux; NEE emits surfaceEmission*EMISSIVE_SCALE.
    return max(lightList.lights[rawIdx].colorAndMeta.w, 0.0) * EMISSIVE_SCALE;
}

struct LightChoice {
    float threshold;
    uint emitterKey;
    uint partner;
    float probability;
};

uvec4 packLightChoice(float threshold, uint key, uint partner, float probability) {
    return uvec4(floatBitsToUint(threshold), key, partner, floatBitsToUint(probability));
}

LightChoice lightChoice(uint page, uint index) {
    uvec4 choice = lumSampling.pages[page].aliases[index];
    return LightChoice(uintBitsToFloat(choice.x), choice.y, choice.z, uintBitsToFloat(choice.w));
}

// Zero is a free bucket. The prefix narrows the search, the full key confirms it.
uint lumReverseEntry(uint key, uint index) { return (key << 8u) | (index + 1u); }

uint lumPageCount(uint state) { return state & 255u; }
float lumPageIrradiance(uint state) { return unpackHalf2x16((state >> 8u) & 0xffffu).x; }
float lumPageSunFraction(uint state) { return float((state >> 24u) & 0xfu) * (1.0 / 15.0); }

uint lumPageDistribution(float total, uint count) {
    uint irr16 = packHalf2x16(vec2(min(total, 65000.0), 0.0)) & 0xffffu;
    return (irr16 << 8u) | count;
}

uint lumGridHashIndex(uint key, uint probe) {
    return (((key * 2654435761u) >> 25u) + probe) & (LUM_GRID_HASH_SIZE - 1u);
}

// ---- Runtime O(1) alias sampling + reverse lookup ----
bool lumSampleO1(uint slotIdx, uint count, float u, out uint emitterIdx, out float pmf) {
    emitterIdx = LUM_INVALID_EMITTER; pmf = 0.0;
    if (count == 0u) return false;
    float scaled = u * float(count);
    uint i = min(uint(scaled), count - 1u);
    float frac = scaled - float(i);
    LightChoice s = lightChoice(slotIdx, i);
    if (frac >= s.threshold) s = lightChoice(slotIdx, s.partner);
    uint key = s.emitterKey;
    pmf = s.probability;
    if (pmf <= 0.0) return false;
    uint raw;
    if (!lumResolveEmitterKey(key, raw)) return false;
    emitterIdx = raw;
    return true;
}

float lumLookupProb(uint slotIdx, uint emitterIdx) {
    uint emitterKey = emitterWorldKey(emitterIdx);
    for (uint probe = 0u; probe < LUM_GRID_HASH_SIZE; ++probe) {
        uint h = lumGridHashIndex(emitterKey, probe);
        uint entry = lumSampling.pages[slotIdx].reverseHash[h];
        if (entry == 0u) return 0.0;
        if ((entry >> 8u) == (emitterKey & 0x00ffffffu)) {
            uint localSlot = (entry & 255u) - 1u;
            LightChoice choice = lightChoice(slotIdx, localSlot);
            if (choice.emitterKey == emitterKey) return choice.probability;
        }
    }
    return 0.0;
}

#endif
