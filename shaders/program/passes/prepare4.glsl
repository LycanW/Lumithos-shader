// Publish the half of the surface cache traced by prepare3.
layout(local_size_x = 64) in;
#include "/lib/SurfaceCachePublish.glsl"

const ivec3 workGroups = ivec3(2048, 1, 1); // Same pair dispatch as prepare3.

void main() {
    uint pair = gl_GlobalInvocationID.x;
    if (pair < SC_TOTAL_SLOTS / 2u) scPublishLighting(pair);
}
