#ifndef LIB_LUMISTRAL_GRID_TABLE_GLSL
#define LIB_LUMISTRAL_GRID_TABLE_GLSL

#include "/lib/lighting/EmitterIndex.glsl"
#include "/lib/sampling/SamplingStorage.glsl"

// Per-group scratch for the top-64 reduction, alias table and reverse lookup.
shared uint  lumCandIds[128];
shared float lumCandW[128];
shared uint  lumHashScratch[128];
shared float lumVoseScaled[64];
shared float lumVoseProbs[64];
shared float lumVoseThresh[64];
shared uint  lumVosePartner[64];
shared uint  lumSmallStack[64];
shared uint  lumLargeStack[64];
shared float lumCellTotal;
shared uint  lumAliasCount;

// One work group owns a page. Selection, forward probabilities and
// reverse MIS must always be published from the same set of live keys.
void lumPublishAliases(uint slotIdx, uint size, uint lane) {
    lumHashScratch[lane] = 0u;
    lumHashScratch[lane + LUM_GRID_K] = 0u;
    barrier();
    if (lane == 0u) {
        // A normal build has a sorted prefix. Retirement can leave
        // holes. Compact in order before deriving the conditional PMF.
        uint finalN = 0u;
        float total = 0.0;
        for (uint i = 0u; i < size; ++i) {
            float w = lumCandW[i];
            if (w <= 0.0) continue;
            total += w;
            lumCandIds[finalN] = lumCandIds[i];
            lumCandW[finalN++] = w;
        }
        if (total > 0.0 && finalN > 0u) {
            uint sTop = 0u, lTop = 0u;
            for (uint i = 0u; i < finalN; ++i) {
                float p = lumCandW[i] / total;
                lumVoseProbs[i] = p;
                float sc = p * float(finalN);
                lumVoseScaled[i] = sc;
                lumVoseThresh[i] = 1.0;
                lumVosePartner[i] = i;
                if (sc < 1.0) lumSmallStack[sTop++] = i;
                else lumLargeStack[lTop++] = i;
            }
            while (sTop > 0u && lTop > 0u) {
                uint s = lumSmallStack[--sTop];
                uint l = lumLargeStack[--lTop];
                lumVoseThresh[s] = saturate(lumVoseScaled[s]);
                lumVosePartner[s] = l;
                lumVoseScaled[l] = (lumVoseScaled[l] + lumVoseScaled[s]) - 1.0;
                if (lumVoseScaled[l] < 1.0) lumSmallStack[sTop++] = l;
                else lumLargeStack[lTop++] = l;
            }
            for (uint i = 0u; i < finalN; ++i) {
                uint eid = emitterWorldKey(lumCandIds[i]);
                for (uint probe = 0u; probe < LUM_GRID_HASH_SIZE; ++probe) {
                    uint h = lumGridHashIndex(eid, probe);
                    if (lumHashScratch[h] == 0u) {
                        lumHashScratch[h] = (eid << 8u) | (i + 1u);
                        break;
                    }
                }
            }
        } else {
            finalN = 0u;
        }
        lumAliasCount = finalN;
        lumCellTotal = total;
    }
    barrier();

    uint nOut = lumAliasCount;
    if (lane < LUM_GRID_K) {
        if (lane < nOut) {
            lumSampling.pages[slotIdx].aliases[lane] = uvec4(
                floatBitsToUint(lumVoseThresh[lane]),
                emitterWorldKey(lumCandIds[lane]),
                lumVosePartner[lane],
                floatBitsToUint(lumVoseProbs[lane])
            );
        } else {
            lumSampling.pages[slotIdx].aliases[lane] = uvec4(0u);
        }
    }
    lumSampling.pages[slotIdx].reverseHash[lane] = lumHashScratch[lane];
    lumSampling.pages[slotIdx].reverseHash[lane + 64u] = lumHashScratch[lane + 64u];
}

uint lumPageDistribution(float total, uint count) {
    uint irr16 = packHalf2x16(vec2(min(total, 65000.0), 0.0)) & 0xffffu;
    return (irr16 << 8u) | count;
}

#endif
