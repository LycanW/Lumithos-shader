// Luminolith sampling maintenance:
//  1) Publish the light tables scored by prepare3_b
//  2) Plan B resolveGuideGrid for previous-frame dirty guide cells
//  3) SHaRC resolve for previous-frame screen and secondary-hit updates
#define LUMISTRAL_SAMPLING_BUILD
#define LUMI_TRACE_VISIBILITY
#include "/program/IrisBindings.glsl"
#include "/lib/sampling/PathContinuation.glsl"
#include "/lib/cache/CacheWrite.glsl"
#include "/lib/lighting/EmitterUpdates.glsl"

#define STAGE_TRACE_ORDER
#include "/lib/trace/TraceOrder.glsl"

layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(2048, 1, 1);

void main() {
    #ifdef ORDER_SPECULAR_RAYS
        prepareTraceOrder();
    #endif
    uint gid = gl_WorkGroupID.x;
    uint lane = gl_LocalInvocationIndex;
    uint gtid = gid * 64u + lane;
    uint totalThreads = 2048u * 64u;
    if (gtid == 0u) scResetJobs();

    if (gid < LUM_MAX_BUILD_BATCH) {
        lumBuildGridCell(gid);
    }

    uint dirtyCount = min(lumSampling.guideControl[0], LUM_PG_SLOTS);
    uint guideIters = (dirtyCount + 2047u) / 2048u;
    for (uint k = 0u; k < guideIters; ++k) {
        uint gi = gid + k * 2048u;
        uint slot = 0xffffffffu;
        if (gi < dirtyCount) slot = lumSampling.guideDirty[gi];
        lumPgResolveCell(slot, lane);
    }

    for (uint slot = gtid; slot < SC_TOTAL_SLOTS; slot += totalThreads) {
        lumSharcResolveSlot(slot);
        // The deposits just resolved came from the previous lighting state.
        if (lightList.cellMeta[EDIT_FLAGS].w != 0u) {
            uint key = scReadKey(slot);
            if (key != 0u && localEmittersChanged(scCenterVoxel(key))) {
                scClearEntry(slot);
            }
        }
    }
}
