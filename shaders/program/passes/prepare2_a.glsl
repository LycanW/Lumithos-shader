// Compact accepted emitters into contiguous per-cell ranges, pack 16 B RIS records,
// and build cell-local inclusive flux CDFs. Uses 512 threads to hide SSBO latency without inner barriers.
#include "/lib/Resources.glsl"

layout(local_size_x = 512) in;
const ivec3 workGroups = ivec3(1, 1, 1);

shared uint bases[LIGHT_CELL_TOTAL];
shared uint counts[LIGHT_CELL_TOTAL];
shared uint wgScan[512];

void main() {
    uint lane = gl_LocalInvocationIndex;
    uint count = emitterCandidateCount();

    // 1) Parallel exclusive scan over the 600 cell counts (2 elements per lane across 512 lanes).
    uint c0 = (lane < LIGHT_CELL_TOTAL) ? lightList.cellMeta[lane].y : 0u;
    uint id1 = lane + 512u;
    uint c1 = (id1 < LIGHT_CELL_TOTAL) ? lightList.cellMeta[id1].y : 0u;
    uint localSum = c0 + c1;
    wgScan[lane] = localSum;
    barrier();
    for (uint offset = 1u; offset < 512u; offset <<= 1u) {
        uint prev = (lane >= offset) ? wgScan[lane - offset] : 0u;
        barrier();
        wgScan[lane] += prev;
        barrier();
    }
    uint base0 = wgScan[lane] - localSum;
    if (lane < LIGHT_CELL_TOTAL) {
        bases[lane] = base0;
        counts[lane] = c0;
        lightList.cellMeta[lane].x = base0;
        lightList.cellMeta[lane].z = 0u;
    }
    if (id1 < LIGHT_CELL_TOTAL) {
        uint base1 = base0 + c0;
        bases[id1] = base1;
        counts[id1] = c1;
        lightList.cellMeta[id1].x = base1;
        lightList.cellMeta[id1].z = 0u;
    }
    barrier();

    // 2) Scatter accepted lights into contiguous cell-ordered compact arrays (512 lanes in parallel).
    for (uint i = lane; i < count; i += 512u) {
        uint ticket = lightList.pending[i];
        if (ticket == 0u) continue;
        uvec2 cellRank = decodeEmitterTicket(ticket);
        uint dst = bases[cellRank.x] + cellRank.y;
        vec4 pAndR = lightList.lights[i].posAndPower;
        float flux = clamp(lightList.lights[i].colorAndMeta.w, 0.0, 60000.0);
        lightList.compactRawIdx[dst] = i;
        lightList.lightToCompact[i] = dst;
        lightList.compactLights[dst] = vec4(pAndR.xyz, uintBitsToFloat(packHalf2x16(vec2(flux, pAndR.w))));
        lightList.compactCdf[dst] = flux;
    }
    memoryBarrierBuffer();
    barrier();

    // 3) One thread per non-empty cell builds its inclusive flux CDF with zero inner barriers.
    for (uint id = lane; id < LIGHT_CELL_TOTAL; id += 512u) {
        uint cnt = counts[id];
        if (cnt == 0u) continue;
        uint cBase = bases[id];
        float running = 0.0;
        for (uint k = 0u; k < cnt; ++k) {
            running += lightList.compactCdf[cBase + k];
            lightList.compactCdf[cBase + k] = running;
        }
        lightList.cellMeta[id].z = floatBitsToUint(running);
    }
}
