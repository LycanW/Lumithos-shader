#ifndef LUMI_OCCUPANCY_IMAGES_GLSL
#define LUMI_OCCUPANCY_IMAGES_GLSL

// ---- Voxel Grid & 64-Way Occupancy Hierarchy ----
#ifdef STAGE_VOXEL_GRID_WRITE
    layout(r16ui) uniform uimage3D voxelGridImg;
#else
    uniform usampler3D voxelGridTex;
#endif

#ifdef STAGE_BRICK_WRITE
    layout(r8ui) uniform uimage3D brickOccImg;
#else
    uniform usampler3D brickOccTex;
#endif

#ifdef STAGE_SUPER_WRITE
    layout(r8ui) uniform uimage3D superOccImg;
#else
    uniform usampler3D superOccTex;
#endif

#endif
