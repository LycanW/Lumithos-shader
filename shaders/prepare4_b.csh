#version 460 compatibility
#ifdef IRIS_FEATURE_RAY_QUERY
#extension GL_EXT_ray_query : require
#include "/lib/TerrainRayQuery.glsl"

uniform accelerationStructureEXT iris_terrainScene;
#endif
layout(local_size_x = 1) in;
const ivec3 workGroups = ivec3(1, 1, 1);

void main() {
#ifdef IRIS_FEATURE_RAY_QUERY
    // Bind the scene in its own pass so the benchmark includes the build and its barriers.
    rayQueryEXT query;
    rayQueryInitializeEXT(query, iris_terrainScene, gl_RayFlagsNoOpaqueEXT, 1u,
                          vec3(80.5, 48.5, 80.5), 0.0, vec3(1.0, 0.0, 0.0), 80.0);
    terrainQuery.probe = rayQueryProceedEXT(query) ? 1u : 0u;
#endif
}
