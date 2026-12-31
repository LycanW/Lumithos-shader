#define LUMI_READONLY_REFLECTION_GEOMETRY
#define LUMI_OPAQUE_TERRAIN_TRACE
// FSR does not change depthtex1, G-buffer surfaces or the scene. Deposit
// SHaRC samples separately so full-screen FSR threads never carry a ray path.
layout(local_size_x = 8, local_size_y = 8) in;
const vec2 workGroupsRender = vec2(0.0625, 0.0625);
#define LUMI_TRACE_VISIBILITY
#include "/program/IrisBindings.glsl"
#include "/lib/cache/CacheUpdate.glsl"

void main() {
    ivec2 tileCount = (ivec2(screenSize()) + int(SHARC_TILE_SIZE) - 1) / int(SHARC_TILE_SIZE);
    uint budget = lumSharcBudget(tileCount);
    uint lanes = gl_WorkGroupSize.x * gl_WorkGroupSize.y;
    uint group = gl_WorkGroupID.y * gl_NumWorkGroups.x + gl_WorkGroupID.x;
    // A group covers a 128x128 display region. Each region contains at
    // most 26x26 tiles. Two batches of ceil(26*26/32) fit in its 64 lanes.
    uint job = group * lanes + gl_LocalInvocationIndex;
    if (job < 2u * budget) lumSharcUpdate(job, tileCount, budget);
}
