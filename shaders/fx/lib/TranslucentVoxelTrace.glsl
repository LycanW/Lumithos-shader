// The host supplies VOXEL_TRACE_CELL_BOUNDS before including this file.
#include "/fx/lib/VoxelReflectionRecord.glsl"

#define LUMI_VGR_RECORD_TRACE
#define VOXEL_TRACE_FUNCTION traceTranslucentVoxelRecord
#include "/lib/trace/VoxelRayTraversal.glsl"
#undef VOXEL_TRACE_FUNCTION
#undef LUMI_VGR_RECORD_TRACE

TraceHit traceScene(vec3 origin, vec3 direction, int maxSteps, float atlasLod, bool passTranslucent, bool includeEntities) {
    VoxelHitRecord record = traceTranslucentVoxelRecord(origin, direction, maxSteps, atlasLod, passTranslucent, includeEntities);
    return resolveVoxelHitRecord(record, origin, direction, atlasLod);
}
