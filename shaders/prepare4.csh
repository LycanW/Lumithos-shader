#version 430 compatibility
#include "/lib/SceneGeo.glsl"
#ifdef IRIS_FEATURE_RAY_QUERY
#include "/lib/TerrainRayQuery.glsl"
#endif

layout(local_size_x = 8, local_size_y = 4, local_size_z = 8) in;
const ivec3 workGroups = ivec3(20, 24, 20); // 160 x 96 x 160 voxels

void main() {
    ivec3 voxel = ivec3(gl_GlobalInvocationID);
    if (texelFetch(voxelGridTex, voxel, 0).r == 0u) return;

    uint cell = voxelLinearIndex(voxel);
    uint next = surfacePool.surfaces[cell].primHead & PRIM_END;
#ifdef IRIS_FEATURE_RAY_QUERY
    if (next == PRIM_END) return;
    vec3 cellLow = vec3(1e10);
    vec3 cellHigh = vec3(-1e10);
#endif
    for (int rank = 0; rank < TERRAIN_TRACE_MAX_PRIMITIVES && next != PRIM_END; rank += TERRAIN_TRACE_GROUP_SIZE) {
        uint first = next;
        vec3 low = vec3(4.0);
        vec3 high = vec3(-4.0);
        int member = 0;
        for (; member < TERRAIN_TRACE_GROUP_SIZE; ++member) {
#ifdef IRIS_FEATURE_RAY_QUERY
            if (next == PRIM_END) break;
#else
            if (next == PRIM_END) return;
#endif
            vec3 p, e1, e2;
            uint current = next;
            unpackScenePrimGeo(current, p, e1, e2, next);
            low = min(low, min(p, min(p + e1, p + e2)));
            high = max(high, max(p, max(p + e1, p + e2)));
        }
#ifdef IRIS_FEATURE_RAY_QUERY
        cellLow = min(cellLow, low);
        cellHigh = max(cellHigh, high);
        if (member < TERRAIN_TRACE_GROUP_SIZE) break;
#endif
        if (any(lessThan(low, vec3(-2.0))) || any(greaterThan(high, vec3(2.0)))) continue;
        // Store outward-rounded bounds and the link beyond this group in the existing terrain metadata.
        uvec3 lo = uvec3(floor((low + 2.0) * 31.0));
        uvec3 hi = uvec3(ceil((high + 2.0) * 31.0));
        uint upper = ((hi.y >> 4u) | (hi.z << 3u)) << 21u;
        primPool.prims[first].meta.z = 0x80000000u | upper | next;
        primPool.prims[first].meta.w = lo.x | (lo.y << 7u) | (lo.z << 14u) | (hi.x << 21u) | (hi.y << 28u);
    }
#ifdef IRIS_FEATURE_RAY_QUERY
    uint index = atomicAdd(terrainQuery.count, 1u);
    if (index < TERRAIN_QUERY_CAPACITY) {
        // Outward padding covers both float rounding and the software triangle edge tolerance.
        vec3 low = vec3(voxel) + cellLow - 0.005;
        vec3 high = vec3(voxel) + cellHigh + 0.005;
        terrainQuery.bounds[index] = TerrainQueryBounds(low.x, low.y, low.z, high.x, high.y, high.z);
        terrainQuery.cells[index] = cell;
    }
#endif
}
