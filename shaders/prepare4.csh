#version 430 compatibility
layout(local_size_x = 8, local_size_y = 4, local_size_z = 8) in;
#include "/lib/SurfaceCachePublish.glsl"
#include "/lib/SceneGeo.glsl"

const ivec3 workGroups = ivec3(20, 24, 20); // 160 x 96 x 160 voxels

void main() {
    uint pair = scInvocationIndex();
    if (pair < SC_TOTAL_SLOTS / 2u) scPublishLighting(pair);
    ivec3 voxel = ivec3(gl_GlobalInvocationID);
    if (!cellHasTerrain(texelFetch(voxelGridTex, voxel, 0).r)) return;

    uint next = surfacePool.surfaces[voxelLinearIndex(voxel)].primHead & PRIM_END;
    for (int rank = 0; rank < TERRAIN_TRACE_MAX_PRIMITIVES && next != PRIM_END; rank += TERRAIN_TRACE_GROUP_SIZE) {
        uint first = next;
        vec3 low = vec3(4.0);
        vec3 high = vec3(-4.0);
        for (int member = 0; member < TERRAIN_TRACE_GROUP_SIZE; ++member) {
            if (next == PRIM_END) return;
            vec3 p, e1, e2;
            uint current = next;
            unpackScenePrimGeo(current, p, e1, e2, next);
            low = min(low, min(p, min(p + e1, p + e2)));
            high = max(high, max(p, max(p + e1, p + e2)));
        }
        if (any(lessThan(low, vec3(-2.0))) || any(greaterThan(high, vec3(2.0)))) continue;
        // Store outward-rounded bounds and the link beyond this group in the existing terrain metadata.
        uvec3 lo = uvec3(floor((low + 2.0) * 31.0));
        uvec3 hi = uvec3(ceil((high + 2.0) * 31.0));
        uint upper = ((hi.y >> 4u) | (hi.z << 3u)) << 21u;
        primPool.prims[first].meta.z = 0x80000000u | upper | next;
        primPool.prims[first].meta.w = lo.x | (lo.y << 7u) | (lo.z << 14u) | (hi.x << 21u) | (hi.y << 28u);
    }
}
