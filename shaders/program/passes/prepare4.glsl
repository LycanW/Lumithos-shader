// Luminolith sampling maintenance:
//  1) Plan A buildGridCells for jobs queued by DrainGrid / scanPrimaryGrid
//  2) Plan B resolveGuideGrid for previous-frame dirty guide cells
//  3) SHaRC resolve for previous-frame screen-tile irradiance accumulation
#define LUMISTRAL_SAMPLING_BUILD
#include "/lib/LumistralPath.glsl"

layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(2048, 1, 1);

void main() {
    uint gid = gl_WorkGroupID.x;
    uint lane = gl_LocalInvocationIndex;
    uint gtid = gid * 64u + lane;
    uint totalThreads = 2048u * 64u;

    uint jobCount = min(lumSampling.gridControl[0], LUM_MAX_BUILD_BATCH);
    if (gid < jobCount) {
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
    }
}
