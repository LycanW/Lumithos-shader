#define LUMISTRAL_SAMPLING_BUILD
#include "/program/IrisBindings.glsl"
#include "/lib/sampling/PathContinuation.glsl"

layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(8, 1, 1);

void main() {
    lumPlaceGridProbes(gl_WorkGroupID.x);
}
