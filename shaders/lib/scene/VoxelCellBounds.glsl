#ifndef LIB_VOXEL_CELL_BOUNDS_GLSL
#define LIB_VOXEL_CELL_BOUNDS_GLSL

#if defined(STAGE_VOXEL_CELL_BOUNDS)
layout(std430, binding = 9) writeonly restrict buffer VoxelCellBounds {
#else
layout(std430, binding = 9) readonly restrict buffer VoxelCellBounds {
#endif
    // CELL_PRIMITIVES: bounds, with packet/primitive head in x's low 21 bits.
    // CELL_UNIFORM_CUBE: face descriptor and tint/sky. The cases are disjoint.
    // One 8-byte record per cell, then optional packets in the same units.
    // An unsized array avoids linking a multi-million-element fixed prefix.
    uvec2 records[];
} voxelCellBounds;

#include "/fx/lib/VoxelTraceBounds.glsl"
#ifdef TRACK2_PACKET_BOUNDS
#include "/lib/scene/VoxelPacket.glsl"
#endif

#endif
