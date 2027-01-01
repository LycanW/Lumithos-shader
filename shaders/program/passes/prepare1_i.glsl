#include "/program/IrisBindings.glsl"
layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(4096,1,1);
#include "/lib/lighting/EmitterMeasure.glsl"

void main() {
    if (REPACK_MEASUREMENTS != 0u && gl_WorkGroupID.x < emitterCandidateCount())
        measureOwner(gl_WorkGroupID.x,true);
}
