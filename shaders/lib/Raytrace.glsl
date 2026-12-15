#ifndef LIB_RAYTRACE_GLSL
#define LIB_RAYTRACE_GLSL

#include "/fx/lib/VoxelTraceHit.glsl"
#include "/lib/VoxelCellBounds.glsl"

#define TRACE_TERRAIN_GROUPS
#define VOXEL_TRACE_CELL_BOUNDS(cell, slot) (cellHasTerrain(cell) ? voxelCellBounds.cells[slot] : uvec2(0u))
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
    return traceVoxelSegment(vOrigin, rayDir, targetDist, 34, 1.0);
}
#endif
#undef VOXEL_TRACE_CELL_BOUNDS
#undef TRACE_TERRAIN_GROUPS

TraceHit traceScene(vec3 worldOrigin, vec3 rayDir, int maxSteps, float atlasLod, bool passTranslucent) {
    return traceScene(worldOrigin, rayDir, maxSteps, atlasLod, passTranslucent, false);
}

TraceHit traceScene(vec3 worldOrigin, vec3 rayDir, int maxSteps, float atlasLod) {
    return traceScene(worldOrigin, rayDir, maxSteps, atlasLod, true);
}

#endif
