#version 430 compatibility
#ifdef IRIS_FEATURE_RAY_QUERY
#include "/lib/TerrainRayQuery.glsl"
#endif
layout(local_size_x = 1) in;
const ivec3 workGroups = ivec3(1, 1, 1);

void main() {
#ifdef IRIS_FEATURE_RAY_QUERY
    terrainQuery.count = 0u;
#endif
}
