#ifndef LIB_RAYTRACE_GLSL
#define LIB_RAYTRACE_GLSL

#include "/fx/lib/VoxelTraceHit.glsl"
#include "/lib/VoxelCellBounds.glsl"

#define TRACE_TERRAIN_GROUPS
#define VOXEL_TRACE_CELL_BOUNDS(cell, slot) (((cell) & (CELL_PRIMITIVES | CELL_UNIFORM_CUBE)) != 0u ? voxelCellBounds.cells[slot] : uvec2(PRIM_END, 0u))
#ifdef LUMI_TRANSLUCENT_VGR_RECORD
#include "/fx/lib/TranslucentVoxelTrace.glsl"
#else
#define VOXEL_TRACE_KEEP_HIT_SAMPLE
#define VOXEL_TRACE_FUNCTION traceScene
#include "/fx/lib/VoxelRayTraversal.glsl"
#undef VOXEL_TRACE_FUNCTION
#undef VOXEL_TRACE_KEEP_HIT_SAMPLE
#endif

#ifdef TRACE_LOCAL_LIGHTS
#define VOXEL_TRACE_VISIBILITY
#define VOXEL_TRACE_FUNCTION traceVoxelSegment
#include "/fx/lib/VoxelRayTraversal.glsl"
#undef VOXEL_TRACE_FUNCTION
#undef VOXEL_TRACE_VISIBILITY

// Local emitters are within 16 blocks plus the offset to the sampled surface.
// Exclude only the endpoint. A blocker in the emitter's own voxel still casts a shadow.
vec3 traceVisibility(vec3 vOrigin, vec3 rayDir, float distanceToLight) {
    float targetDist = distanceToLight - max(2e-5, distanceToLight * 1.2e-6);
    return traceVoxelSegment(vOrigin, rayDir, targetDist, VOXEL_TRACE_MAX_STEPS, 1.0);
}
#endif
#undef VOXEL_TRACE_CELL_BOUNDS
#undef TRACE_TERRAIN_GROUPS

TraceHit traceScene(vec3 worldOrigin, vec3 rayDir, float atlasLod, bool passTranslucent, bool includeEntities) {
    return traceScene(worldOrigin, rayDir, VOXEL_TRACE_MAX_STEPS, atlasLod, passTranslucent, includeEntities);
}

TraceHit traceScene(vec3 worldOrigin, vec3 rayDir, float atlasLod, bool passTranslucent) {
    return traceScene(worldOrigin, rayDir, atlasLod, passTranslucent, false);
}

#endif
