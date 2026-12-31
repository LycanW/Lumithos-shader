#ifndef LIB_VOXEL_CELL_BOUNDS_GLSL
#define LIB_VOXEL_CELL_BOUNDS_GLSL

#define LUMI_SCRATCH_CELL_BOUNDS
#include "/lib/scene/SceneScratch.glsl"

#include "/lib/scene/VoxelTraceBounds.glsl"
#ifdef TRACK2_PACKET_BOUNDS
#include "/lib/scene/VoxelPacket.glsl"
#endif

#endif
