#ifndef LIB_RAYTRACE_GLSL
#define LIB_RAYTRACE_GLSL

// Pass capabilities are fixed before importing any sampling or shading code.
// Both variants use one traversal body. Only scene hits can include entities.
#include "/lib/trace/VoxelTraceHit.glsl"
#include "/lib/scene/VoxelCellBounds.glsl"

#define TRACE_TERRAIN_GROUPS
#define VOXEL_TRACE_CELL_BOUNDS(cell, slot) (((cell) & (CELL_PRIMITIVES | CELL_UNIFORM_CUBE)) != 0u ? voxelCellBounds.records[slot] : uvec2(PRIM_END, 0u))
// Trace and shade within one invocation. Keep the winning material sample.
#define VOXEL_TRACE_KEEP_HIT_SAMPLE
#define VOXEL_TRACE_FUNCTION traceScene
#include "/lib/trace/VoxelRayTraversal.glsl"
#undef VOXEL_TRACE_FUNCTION
#undef VOXEL_TRACE_KEEP_HIT_SAMPLE

#ifdef LUMI_TRACE_VISIBILITY
#define VOXEL_TRACE_VISIBILITY
#define VOXEL_TRACE_FUNCTION traceVoxelSegment
#include "/lib/trace/VoxelRayTraversal.glsl"
#undef VOXEL_TRACE_FUNCTION
#undef VOXEL_TRACE_VISIBILITY

// Exclude only the endpoint. A blocker in the emitter's own voxel still casts a shadow.
vec3 traceVisibility(vec3 vOrigin, vec3 rayDir, float distanceToLight, float atlasLod, uint targetPrimitive) {
    float targetDist = distanceToLight - max(2e-5, distanceToLight * 1.2e-6);
    return traceVoxelSegment(vOrigin, rayDir, targetDist, VOXEL_TRACE_MAX_STEPS, atlasLod, targetPrimitive);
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
