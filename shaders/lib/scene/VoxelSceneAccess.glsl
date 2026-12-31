// Read-only passes opt in before loading host resources.
#ifdef LUMI_READONLY_REFLECTION_GEOMETRY
    #define REFLECTION_GEOMETRY_ACCESS readonly restrict
#elif defined(STAGE_VOXEL_CELL_BOUNDS) || defined(STAGE_CUTOUT_KEYS)
    // One writer per terrain record; later passes see the dispatch barrier.
    #define REFLECTION_GEOMETRY_ACCESS restrict
#else
    #define REFLECTION_GEOMETRY_ACCESS coherent
#endif

const vec3 VOXEL_GRID_CENTER = vec3(VOXEL_RES_XZ, VOXEL_RES_Y, VOXEL_RES_XZ) * 0.5;
const int VOXEL_BRICK_COUNT = BRICK_RES_XZ * BRICK_RES_Y * BRICK_RES_XZ;
const int VOXEL_SUPER_COUNT = SUPER_RES_XZ * SUPER_RES_Y * SUPER_RES_XZ;

// X is contiguous, followed by Z and then Y, for terrain and entity nodes.
uint voxelNodeIndex(ivec3 node, int width) {
    return uint(node.x + width * (node.z + width * node.y));
}

uint voxelBrickIndex(ivec3 brick) {
    return voxelNodeIndex(brick, BRICK_RES_XZ);
}

uint voxelOccupancyWord(uint node) { return node >> 5u; }
uint voxelOccupancyMask(uint node) { return 1u << (node & 31u); }

ivec3 sceneCell(uint id) {
    const uint w = uint(VOXEL_RES_XZ);
    return ivec3(id % w, id / (w * w), id / w % w);
}

#include "/lib/scene/VoxelFace.glsl"
