// Compact accepted emitters into contiguous per-cell ranges, pack 16 B RIS records,
// and build cell-local inclusive flux CDFs. Uses 512 threads to hide SSBO latency without inner barriers.
#include "/lib/EmitterIndex.glsl"

layout(local_size_x = 512) in;
const ivec3 workGroups = ivec3(1, 1, 1);

shared uint bases[LIGHT_CELL_TOTAL];
shared uint counts[LIGHT_CELL_TOTAL];
shared uint wgScan[512];
shared uint setChanged;
const uint WEIGHTS_CHANGED = 1u;
const uint MEMBERSHIP_CHANGED = 2u;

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

    // Each accepted voxel owns exactly one emitter. Compare the previous set
    // through that index before overwriting it, independent of scatter order.
    uint accepted = wgScan[511];
    uint previous = EMITTER_SET_SIZE;
    if (lane == 0u) setChanged = accepted != previous ? MEMBERSHIP_CHANGED : 0u;
    barrier();
    if (accepted == previous) {
        for (uint i = lane; i < previous; i += gl_WorkGroupSize.x) {
            uvec4 old = uvec4(EMITTER_HISTORY(i), EMITTER_HISTORY_SHAPE(i));
            ivec3 voxel = decodeWorldVoxelKey(old.x);
            uint raw = EMITTER_INVALID_INDEX;
            if (!inVoxelBounds(voxel) || !findEmitter(voxel, raw) || raw >= count) {
                atomicOr(setChanged, MEMBERSHIP_CHANGED);
                break;
            }
            if (any(notEqual(old, emitterGridRecord(raw)))) atomicOr(setChanged, WEIGHTS_CHANGED);
        }
    }
    memoryBarrierBuffer();
    barrier();
    if (lane == 0u) {
        if (setChanged != 0u) lightList.emitterRevision++;
        if ((setChanged & MEMBERSHIP_CHANGED) != 0u)
            EMITTER_MEMBERSHIP_REVISION = lightList.emitterRevision;
        EMITTER_SET_SIZE = accepted;
    }

    // 2) Scatter accepted lights into contiguous cell-ordered compact arrays (512 lanes in parallel).
    for (uint i = lane; i < count; i += 512u) {
        uint ticket = lightList.pending[i];
        if (ticket == 0u) continue;
        uvec2 cellRank = decodeEmitterTicket(ticket);
        uint dst = bases[cellRank.x] + cellRank.y;
        uvec4 record = emitterGridRecord(i);
        EMITTER_HISTORY(dst) = record.xy;
        EMITTER_HISTORY_SHAPE(dst) = record.zw;
        SceneLight light = lightList.lights[i];
        float flux = clamp(light.colorAndMeta.w, 0.0, 60000.0);
        lightList.compactRawIdx[dst] = i;
        lightList.lightToCompact[i] = dst;
        lightList.compactLights[dst] = vec4(light.posAndPower.xyz, uintBitsToFloat(packEmitterFluxReach(light)));
        lightList.compactCdf[dst] = flux;
    }
    memoryBarrierBuffer();
    barrier();

    // The first 60 spare words index the 10-wide rows. All samplers use
    // the same mask, even when the camera moved since the previous frame.
    if (lane < uint(LIGHT_CELL_Y * LIGHT_CELL_XZ)) {
        uint mask = 0u;
        for (uint x = 0u; x < uint(LIGHT_CELL_XZ); ++x)
            mask |= uint(counts[lane * uint(LIGHT_CELL_XZ) + x] != 0u) << x;
        lightList.cellMeta[lane].w = mask;
    }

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
