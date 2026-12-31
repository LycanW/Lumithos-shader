// Each active page nominates itself for one free build slot. The oldest
// publication wins there, even while animated emitters change every frame.
#include "/program/IrisBindings.glsl"
#include "/lib/sampling/LightGridTable.glsl"
#include "/lib/lighting/EmitterUpdates.glsl"

layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(256, 1, 1);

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
        for (uint i = 0u; i < (state & 255u); ++i) {
            uint raw;
            if (!lumResolveEmitterKey(lumSampling.pages[slot].aliases[i].y, raw)) {
                retired[atomicAdd(retireCount, 1u)] = slot;
                break;
            }
        }
    }
    barrier();
    for (uint j = 0u; j < retireCount; ++j) {
        uint page = retired[j];
        uint old = lumSampling.gridSlots[page].z;
        uint n = old & 255u;
        if (lane < n) {
            uvec4 a = lumSampling.pages[page].aliases[lane];
            uint raw;
            bool live = lumResolveEmitterKey(a.y, raw);
            lumCandIds[lane] = live ? raw : 0u;
            lumCandW[lane] = live ? uintBitsToFloat(a.w) : 0.0;
        }
        lumPublishAliases(page, n, lane);
        if (lane == 0u) {
            float irr = unpackHalf2x16(old >> 8u).x;
            lumSampling.gridSlots[page].z = (old & 0xff000000u)
                | lumPageDistribution(irr * lumCellTotal, lumAliasCount);
        }
        barrier();
    }
}

void main() {
    uint slot = gl_GlobalInvocationID.x;
    if (slot >= LUM_GRID_SLOTS) return;
    uvec4 page = lumSampling.gridSlots[slot];
    if (lightList.cellMeta[EDIT_FLAGS].w != 0u) retireMissingKeys(slot, page.z);
    if ((page.z & LUM_READY_BIT) == 0u || page.w != uint(frameCounter)) return;

    uint revision = lightList.emitterRevision;
    uint age = revision - lumSampling.gridAnchor[slot].w;
    if (age == 0u) return;

    uint newJobs = lumSampling.gridControl[0];
    uint capacity = LUM_MAX_BUILD_BATCH - newJobs;
    // Keep one slot available next frame if new work is crowding out refreshes.
    if (capacity <= 1u) atomicExchange(lumSampling.gridControl[3], uint(frameCounter) + 1u);
    if (capacity == 0u) return;

    // A flux-only change leaves the old PMF usable for MIS. Share a single
    // ticket for these changes. Added or removed lights can use the full batch.
    bool membershipChanged = age > revision - EMITTER_MEMBERSHIP_REVISION;
    uint ticket = newJobs + (membershipChanged ? slot % capacity : 0u);
    uint rank = min(age, 0xffffffffu / LUM_GRID_SLOTS) * LUM_GRID_SLOTS + slot;
    atomicMax(lumSampling.refreshRanks[ticket], rank);
}
