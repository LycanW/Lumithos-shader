#ifndef LIB_EMITTERINDEX_GLSL
#define LIB_EMITTERINDEX_GLSL

#include "/lib/Resources.glsl"

bool findEmitter(ivec3 voxel, out uint index) {
    uint slot = surfacePool.surfaces[voxelLinearIndex(voxel)].primHead >> 21u;
    if (slot == 0u || slot > LIGHT_CELL_CAP) return false;
    uint id = emitterCellId(voxel / LIGHT_CELL_SIZE);
    index = lightList.cellLights[emitterCellBase(id) + slot - 1u];
    return true;
}

// One 32-block cell spans twice the maximum local sampling radius.
// Preserve z/y/x order for both stratified RIS and camera lighting.
struct EmitterNeighborhood {
    uvec2 ranges[8];
    int count;
    uint total;
};

void gatherEmitters(vec3 vPos, out EmitterNeighborhood list) {
    list.count = 0;
    list.total = 0u;
    if (!inVoxelBounds(ivec3(floor(vPos)))) return;
    ivec3 first = ivec3(floor((vPos - 16.0) * (1.0 / float(LIGHT_CELL_SIZE))));
    for (int dz = 0; dz < 2; ++dz) {
        int z = first.z + dz;
        if (z < 0 || z >= LIGHT_CELL_XZ) continue;
        for (int dy = 0; dy < 2; ++dy) {
            int y = first.y + dy;
            if (y < 0 || y >= LIGHT_CELL_Y) continue;
            for (int dx = 0; dx < 2; ++dx) {
                int x = first.x + dx;
                if (x < 0 || x >= LIGHT_CELL_XZ) continue;
                uint id = emitterCellId(ivec3(x, y, z));
                uint count = min(lightList.cellCount[id], LIGHT_CELL_CAP);
                if (count == 0u) continue;
                list.ranges[list.count++] = uvec2(emitterCellBase(id), count);
                list.total += count;
            }
        }
    }
}

// Precondition: rank < list.total.
uint emitterAt(EmitterNeighborhood list, uint rank) {
    for (int i = 0; i < list.count; ++i) {
        uvec2 r = list.ranges[i];
        if (rank < r.y) return lightList.cellLights[r.x + rank];
        rank -= r.y;
    }
    return 0u;
}

#endif
