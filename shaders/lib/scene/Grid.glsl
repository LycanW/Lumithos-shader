#ifndef LUMI_GRID_GLSL
#define LUMI_GRID_GLSL

// The fractional camera translation is already in shifted. Keep the large block
// origin in integer space, including when the offset is negative.
ivec3 worldBlockFromShifted(vec3 shifted) {
    return cameraPositionInt + ivec3(floor(shifted));
}

vec3 worldToVoxelPos(vec3 worldPos) {
    return worldPos + cameraPositionFract + VOXEL_GRID_CENTER;
}

ivec3 worldToVoxelCell(vec3 worldPos) {
    return ivec3(floor(worldToVoxelPos(worldPos)));
}

vec3 voxelToWorldPos(vec3 voxelPos) {
    return voxelPos - cameraPositionFract - VOXEL_GRID_CENTER;
}

bool inVoxelBounds(ivec3 v) {
    // A negative component wraps above the corresponding positive limit.
    return all(lessThan(uvec3(v), uvec3(VOXEL_RES_XZ, VOXEL_RES_Y, VOXEL_RES_XZ)));
}

// Flags are derived from completed shadow geometry, before any scene query.
const uint CELL_TERRAIN = 1u;
const uint CELL_OPAQUE_CUBE = 2u; // With CELL_TERRAIN; otherwise an empty-box scale bit.
const uint CELL_ENTITY = 4u;
// Higher bits belong to the empty box OR an occupied cell, never both.
const uint CELL_PACKETS = 8u;
const uint CELL_BASIS_SHIFT = 4u; // bits 4..5, packet projection
const uint CELL_PRIMITIVES = 64u;
const uint CELL_FACE_SHIFT = 7u;  // bits 7..12, in canonical face order
const uint CELL_FACES = 63u << CELL_FACE_SHIFT;
const uint CELL_UNIFORM_CUBE = 1u << 13u;
#include "/lib/scene/VoxelEmptyBounds.glsl"

bool cellHasTerrain(uint descriptor) {
    return (descriptor & CELL_TERRAIN) != 0u;
}

bool isOpaqueCubeDescriptor(uint descriptor) {
    const uint mask = CELL_TERRAIN | CELL_OPAQUE_CUBE;
    return (descriptor & mask) == mask;
}

#ifndef STAGE_VOXEL_GRID_WRITE
bool cellIsOpaqueCube(ivec3 voxel) {
    return inVoxelBounds(voxel) && isOpaqueCubeDescriptor(texelFetch(voxelGridTex, voxel, 0).r);
}
#endif

#endif
