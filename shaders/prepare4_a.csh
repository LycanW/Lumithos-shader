#version 430 compatibility
#ifdef IRIS_FEATURE_RAY_QUERY
#include "/lib/TerrainRayQuery.glsl"
#endif
layout(local_size_x = 1) in;
const ivec3 workGroups = ivec3(1, 1, 1);

void main() {
#ifdef IRIS_FEATURE_RAY_QUERY
    terrainQuery.buildRange = uvec4(min(terrainQuery.count, TERRAIN_QUERY_CAPACITY), 0u, 0u, 0u);
#endif
}
