#version 430 compatibility
#define STAGE_VOXEL_GRID_WRITE
#include "/lib/Resources.glsl"

layout(local_size_x = 8, local_size_y = 4, local_size_z = 4) in;
const ivec3 workGroups = ivec3(20, 24, 40);

uint emptyCellShift(bool superOccupied, bool brickOccupied) {
    return !superOccupied ? 4u : !brickOccupied ? 2u : 0u;
}

void main() {
    ivec3 v = ivec3(gl_GlobalInvocationID);
    uint terrain = imageLoad(voxelGridImg, v).r & CELL_TERRAIN;
    bool superFilled = texelFetch(superOccTex, v >> 4, 0).r != 0u;
    bool brickFilled = texelFetch(brickOccTex, v >> 2, 0).r != 0u;
    uint terrainShift = emptyCellShift(superFilled, brickFilled);
    uint sceneShift = terrainShift;
    uint slot = voxelLinearIndex(v);
    bool entity = false;
#ifdef ENTITY_REFLECTIONS_ENABLED
    uint superIndex = entityNodeIndex(v >> 4, SUPER_RES_XZ);
    uint brickIndex = entityNodeIndex(v >> 2, BRICK_RES_XZ);
    bool superEntity = (entityPool.superBits[superIndex >> 5u] & (1u << (superIndex & 31u))) != 0u;
    bool brickEntity = (entityPool.brickBits[brickIndex >> 5u] & (1u << (brickIndex & 31u))) != 0u;
    sceneShift = emptyCellShift(superFilled || superEntity, brickFilled || brickEntity);
    entity = brickEntity && entityPool.heads[slot] != PRIM_END;
#endif
    bool solid = terrain != 0u && hasOpaqueCubeFaces(readSurface(slot));
    uint cell = terrain | (solid ? CELL_OPAQUE_CUBE : 0u) | (entity ? CELL_ENTITY : 0u);
    imageStore(voxelGridImg, v, uvec4(cell | (terrainShift << 2u) | (sceneShift << 5u)));
}
