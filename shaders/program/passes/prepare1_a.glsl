#define STAGE_VOXEL_CELL_BOUNDS
#include "/fx/lib/VoxelClassification.glsl"
#include "/fx/lib/VoxelPrimitiveBounds.glsl"
#include "/lib/VoxelCellBounds.glsl"

layout(local_size_x = 8, local_size_y = 4, local_size_z = 4) in;
const ivec3 workGroups = ivec3(20, 24, 40);

void main() {
    ivec3 voxel = ivec3(gl_GlobalInvocationID);
    uint first = classifyVoxel(voxel);
    if (first != PRIM_END) {
        voxelCellBounds.cells[voxelLinearIndex(voxel)] = buildVoxelPrimitiveBounds(first);
    }
}
