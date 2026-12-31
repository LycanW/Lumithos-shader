#define STAGE_VOXEL_CELL_BOUNDS
#define STAGE_VOXEL_GRID_WRITE
#include "/program/IrisBindings.glsl"
#include "/lib/scene/VoxelClassification.glsl"
#include "/lib/scene/VoxelCellBounds.glsl"
#include "/lib/scene/VoxelPrimitiveBounds.glsl"

layout(local_size_x = 8, local_size_y = 4, local_size_z = 4) in;
const ivec3 workGroups = ivec3(20, 24, 40);

void main() {
    ivec3 voxel = ivec3(gl_GlobalInvocationID);
    uint cell;
    uvec2 cube;
    uint first = classifyVoxel(voxel, cell, cube);
    if (first != PRIM_END) {
        voxelCellBounds.records[voxelLinearIndex(voxel)] = buildVoxelPrimitiveBounds(first, cell);
        imageStore(voxelGridImg, voxel, uvec4(cell));
    } else if ((cell & CELL_UNIFORM_CUBE) != 0u) {
        voxelCellBounds.records[voxelLinearIndex(voxel)] = cube;
    }
}
