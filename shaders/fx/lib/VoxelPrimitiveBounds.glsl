#ifndef LIB_VOXEL_PRIMITIVE_BOUNDS_GLSL
#define LIB_VOXEL_PRIMITIVE_BOUNDS_GLSL

#include "/fx/lib/SceneGeo.glsl"
#include "/fx/lib/VoxelTraceBounds.glsl"

// Write skip links for complete groups and enclose the entire traced prefix, including a partial last group.
uvec2 buildVoxelPrimitiveBounds(inout uint next) {
    if (next == PRIM_END) return uvec2(0u);

    vec3 cellLow = vec3(4.0);
    vec3 cellHigh = vec3(-4.0);
    for (int rank = 0; rank < TERRAIN_TRACE_MAX_PRIMITIVES && next != PRIM_END; rank += TERRAIN_TRACE_GROUP_SIZE) {
        uint first = next;
        vec3 low = vec3(4.0);
        vec3 high = vec3(-4.0);
        int member = 0;
        for (; member < TERRAIN_TRACE_GROUP_SIZE && next != PRIM_END; ++member) {
            vec3 p0, e1, e2;
            uint current = next;
            uvec4 trav = PRIM_TRAVERSAL(current);
            next = trav.y;
            unpackScenePrimGeo(PRIM_GEO(current), trav.x, p0, e1, e2);
            low = min(low, min(p0, min(p0 + e1, p0 + e2)));
            high = max(high, max(p0, max(p0 + e1, p0 + e2)));
            if (isSceneQuad(trav.x)) {
                vec3 p3 = p0 + e2 - e1;
                low = min(low, p3);
                high = max(high, p3);
            }
        }
        if (member == TERRAIN_TRACE_GROUP_SIZE) {
            uvec2 groupBounds = packVoxelPrimitiveBounds(low, high);
            if (groupBounds.x != 0u) PRIM_TRAVERSAL(first).zw = groupBounds | uvec2(next, 0u);
        }
        cellLow = min(cellLow, low);
        cellHigh = max(cellHigh, high);
    }
    return packVoxelPrimitiveBounds(cellLow, cellHigh);
}

#endif
