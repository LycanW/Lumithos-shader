#include "/program/IrisBindings.glsl"
layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(4096,1,1);
#include "/lib/lighting/EmitterMeasure.glsl"

void main() {
    for (uint i = gl_WorkGroupID.x; i < lightList.lightCount; i += gl_NumWorkGroups.x)
        measureOwner(i,false);
}
