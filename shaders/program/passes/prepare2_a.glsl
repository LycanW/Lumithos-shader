// Publish terrain bounds and skip links before the first radiance cache rays.
layout(local_size_x = 8, local_size_y = 4, local_size_z = 8) in;
#define STAGE_VOXEL_CELL_BOUNDS
#include "/fx/lib/VoxelPrimitiveBounds.glsl"
#include "/lib/VoxelCellBounds.glsl"

const ivec3 workGroups = ivec3(20, 24, 20); // 160 x 96 x 160 voxels

void main() {
    ivec3 voxel = ivec3(gl_GlobalInvocationID);
    if (cellHasTerrain(texelFetch(voxelGridTex, voxel, 0).r)) {
        uint slot = voxelLinearIndex(voxel);
        uint first = surfacePool.surfaces[slot].primHead & PRIM_END;
        if (first != PRIM_END) voxelCellBounds.cells[slot] = buildVoxelPrimitiveBounds(first);
    }
}
