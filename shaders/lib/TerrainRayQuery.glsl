#ifndef LIB_TERRAIN_RAY_QUERY_GLSL
#define LIB_TERRAIN_RAY_QUERY_GLSL

const uint TERRAIN_QUERY_CAPACITY = 131072u;

struct TerrainQueryBounds {
    float minX, minY, minZ;
    float maxX, maxY, maxZ;
};

// The Vulkan builder consumes the 16-byte build range and the 24-byte AABB records.
layout(std430, binding = 7) buffer TerrainQueryInput {
    uvec4 buildRange;
    uint count;
    uint probe;
    uint pad0, pad1;
    TerrainQueryBounds bounds[TERRAIN_QUERY_CAPACITY];
    uint cells[TERRAIN_QUERY_CAPACITY];
} terrainQuery;

#endif
