#ifndef LIB_VOXEL_CELL_BOUNDS_GLSL
#define LIB_VOXEL_CELL_BOUNDS_GLSL

#ifdef TRACK2_PACKET_BOUNDS
// Each byte of xyz holds the projected bound of one primitive. The first
// two loads can reject four records without fetching any indices or edges.
struct VoxelPacket {
    uvec4 lower; // w: next packet or PRIM_END
    uvec4 upper; // w: valid byte mask (bit 7 of each occupied byte)
    uint indices[4];
};
#endif

#if defined(STAGE_VOXEL_CELL_BOUNDS)
layout(std430, binding = 9) writeonly restrict buffer VoxelCellBounds {
#else
layout(std430, binding = 9) readonly restrict buffer VoxelCellBounds {
#endif
    // CELL_PRIMITIVES: bounds, with packet/primitive head in x's low 21 bits.
    // CELL_UNIFORM_CUBE: face descriptor and tint/sky. The cases are disjoint.
#ifdef TRACK2_PACKET_BOUNDS
    uvec2 cells[TOTAL_VOXELS];
    VoxelPacket packets[];
#else
    uvec2 cells[];
#endif
} voxelCellBounds;

#include "/fx/lib/VoxelTraceBounds.glsl"
#ifdef TRACK2_PACKET_BOUNDS
#include "/lib/VoxelPacket.glsl"
#endif

#endif
