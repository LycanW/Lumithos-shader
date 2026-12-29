#include "/fx/lib/VoxelClassification.glsl"

layout(local_size_x = 8, local_size_y = 4, local_size_z = 4) in;
const ivec3 workGroups = ivec3(20, 24, 40);

void main() {
    classifyVoxel(ivec3(gl_GlobalInvocationID));
}
