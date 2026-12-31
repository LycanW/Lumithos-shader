#ifndef LUMI_LIGHT_GRID_REFRESH_GLSL
#define LUMI_LIGHT_GRID_REFRESH_GLSL

#include "/lib/sampling/LightGridTable.glsl"

// Incremental refresh is limited to a handful of pages. Removed emitters
// must disappear immediately even from dormant pages. Keep the surviving
// proposals and their relative weights until the regular Top-K rebuild.
shared uint retired[64];
shared uint retireCount;

void retireMissingKeys(uint slot, uint state) {
    uint lane = gl_LocalInvocationIndex;
    if (lane == 0u) retireCount = 0u;
    barrier();
    if ((state & LUM_READY_BIT) != 0u) {
        for (uint i = 0u; i < lumPageCount(state); ++i) {
            uint raw;
            if (!lumResolveEmitterKey(lightChoice(slot, i).emitterKey, raw)) {
                retired[atomicAdd(retireCount, 1u)] = slot;
                break;
            }
        }
    }
    barrier();
    for (uint j = 0u; j < retireCount; ++j) {
        uint page = retired[j];
        uint old = lumSampling.gridSlots[page].z;
        uint n = lumPageCount(old);
        if (lane < n) {
            LightChoice a = lightChoice(page, lane);
            uint raw;
            bool live = lumResolveEmitterKey(a.emitterKey, raw);
            lumCandIds[lane] = live ? raw : 0u;
            lumCandW[lane] = live ? a.probability : 0.0;
        }
        lumPublishAliases(page, n, lane);
        if (lane == 0u) {
            float irr = lumPageIrradiance(old);
            lumSampling.gridSlots[page].z = (old & 0xff000000u)
                | lumPageDistribution(irr * lumCellTotal, lumAliasCount);
        }
        barrier();
    }
}

#endif
