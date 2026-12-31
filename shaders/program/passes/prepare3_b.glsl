#define LUMISTRAL_SAMPLING_BUILD
#define LUMI_TRACE_VISIBILITY
#include "/program/IrisBindings.glsl"
#include "/lib/sampling/PathContinuation.glsl"

layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(64, 8, 1);

void main() {
    lumScoreGridLight(gl_WorkGroupID.y, gl_GlobalInvocationID.x);
}
