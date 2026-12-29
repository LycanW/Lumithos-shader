// FSR does not change depthtex1, G-buffer surfaces or the scene. Deposit
// SHaRC samples separately so full-screen FSR threads never carry a ray path.
layout(local_size_x = 8, local_size_y = 8) in;
const vec2 workGroupsRender = vec2(0.0625, 0.0625);
#include "/lib/LumistralFrameUpdate.glsl"

void main() {
    ivec2 tileCount = (ivec2(screenSize()) + int(SHARC_TILE_SIZE) - 1) / int(SHARC_TILE_SIZE);
    uint budget = lumSharcBudget(tileCount);
    uint lanes = gl_WorkGroupSize.x * gl_WorkGroupSize.y;
    uint group = gl_WorkGroupID.y * gl_NumWorkGroups.x + gl_WorkGroupID.x;
    uint stride = gl_NumWorkGroups.x * gl_NumWorkGroups.y * lanes;
    // One batch for screen tiles and at most one for secondary hits.
    for (uint job = group * lanes + gl_LocalInvocationIndex; job < 2u * budget; job += stride)
        lumSharcUpdate(job, tileCount, budget);
}
