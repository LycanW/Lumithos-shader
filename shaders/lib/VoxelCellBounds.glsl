#ifndef LIB_VOXEL_CELL_BOUNDS_GLSL
#define LIB_VOXEL_CELL_BOUNDS_GLSL

#if defined(STAGE_VOXEL_CELL_BOUNDS)
layout(std430, binding = 9) writeonly restrict buffer VoxelCellBounds {
#else
layout(std430, binding = 9) readonly restrict buffer VoxelCellBounds {
#endif
    uvec2 cells[TOTAL_VOXELS];
} voxelCellBounds;

#include "/fx/lib/VoxelTraceBounds.glsl"

#endif
