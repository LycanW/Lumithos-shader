// Each active page nominates itself for one free build slot. The oldest
// publication wins there, even while animated emitters change every frame.
#include "/program/IrisBindings.glsl"
#include "/lib/sampling/LightGridRefresh.glsl"
#include "/lib/lighting/EmitterUpdates.glsl"

layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(256, 1, 1);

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
