layout(local_size_x = 8, local_size_y = 4, local_size_z = 8) in;
#include "/lib/SurfaceCachePublish.glsl"
#include "/fx/lib/VoxelPrimitiveBounds.glsl"

const ivec3 workGroups = ivec3(20, 24, 20); // 160 x 96 x 160 voxels

void main() {
    uint pair = scInvocationIndex();
    if (pair < SC_TOTAL_SLOTS / 2u) scPublishLighting(pair);
    buildVoxelPrimitiveBounds(ivec3(gl_GlobalInvocationID));
}
