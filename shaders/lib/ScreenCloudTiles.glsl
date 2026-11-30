#ifndef LIB_SCREEN_CLOUD_TILES_GLSL
#define LIB_SCREEN_CLOUD_TILES_GLSL

#define CLOUD_TILE_SIZE 8 // Half-resolution texels per side.
const uint cloudDispatchColumns = 64u;

// The first three words are the GPU's indirect dispatch command.
layout(std430, binding = 6) buffer ScreenCloudTiles {
    uint groupsX, groupsY, groupsZ, count;
    uint data[]; // Three words per tile: linear tile index, two 32-bit texel masks.
} cloudTiles;

#endif
