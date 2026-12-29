#ifndef LIB_VOXEL_PRIMITIVE_BOUNDS_GLSL
#define LIB_VOXEL_PRIMITIVE_BOUNDS_GLSL

#include "/fx/lib/SceneGeo.glsl"
#include "/fx/lib/VoxelTraceBounds.glsl"
#ifdef TRACK2_CUTOUT_BOUNDS
#include "/lib/CutoutBounds.glsl"
#endif

// The caller owns a nonempty terrain list. Keep the original links and
// primitive IDs intact: emitter sampling and the fallback both need them.
uvec2 buildVoxelPrimitiveBounds(uint head, inout uint cell) {
    uint next = head;
#ifdef TRACK2_PACKET_BOUNDS
    uint capacity = min(uint(voxelCellBounds.packets.length()), PRIM_END);
    uint firstPacket = atomicAdd(primPool.packetCount, 1u);
    uint packet = firstPacket;
    uint basis = 0u;
    uvec3 lower = uvec3(0u), upper = uvec3(0u);
#endif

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
            uvec4 geo = PRIM_GEO(current);
            unpackScenePrimGeo(geo, trav.x, p0, e1, e2);
            bool includeFourth = isSceneQuad(trav.x);
            #ifdef TRACK2_CUTOUT_BOUNDS
                // For a triangle the clipped UV rectangle can have four corners.
                if (clipCutoutBounds(trav.w, p0, e1, e2)) includeFourth = true;
            #endif
            #ifdef TRACK2_PACKET_BOUNDS
                if (packet < capacity) {
                    int index = rank + member;
                    if (index == 0) basis = packetBasis(geo, trav.x);
                    uint lane = uint(index) & 3u;
                    addPacketBounds(p0, e1, e2, includeFourth, basis, lane * 8u, lower, upper);
                    voxelCellBounds.packets[packet].indices[lane] = current;
                    bool last = next == PRIM_END || index + 1 == TERRAIN_TRACE_MAX_PRIMITIVES;
                    if (lane == 3u || last) {
                        uint link = last ? PRIM_END : atomicAdd(primPool.packetCount, 1u);
                        uint activeBytes = PACKET_HIGH_BITS >> (24u - lane * 8u);
                        voxelCellBounds.packets[packet].lower = uvec4(lower, link);
                        voxelCellBounds.packets[packet].upper = uvec4(upper | PACKET_HIGH_BITS, activeBytes);
                        packet = link;
                        lower = upper = uvec3(0u);
                    }
                }
            #endif
            low = min(low, min(p0, min(p0 + e1, p0 + e2)));
            high = max(high, max(p0, max(p0 + e1, p0 + e2)));
            if (includeFourth) {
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
    uvec2 bounds = packVoxelPrimitiveBounds(cellLow, cellHigh);
    #ifdef TRACK2_PACKET_BOUNDS
        // A failed allocation anywhere in the chain leaves the whole cell
        // on its ordinary two-primitive skip links. No partial publication.
        if (packet == PRIM_END && bounds.x != 0u) {
            cell |= CELL_PACKETS | (basis << CELL_BASIS_SHIFT);
            head = firstPacket;
        }
    #endif
    return bounds | uvec2(head, 0u);
}

#endif
