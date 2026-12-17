// Publish the half of the surface cache traced by prepare3.
layout(local_size_x = 64) in;
#include "/lib/SurfaceCacheStorage.glsl"

const ivec3 workGroups = ivec3(2048, 1, 1); // Visit all pairs, including those outside the update queue.

void main() {
    uint pair = gl_GlobalInvocationID.x;
    if (pair < SC_PAIR_COUNT) scPublishLighting(pair);
}
