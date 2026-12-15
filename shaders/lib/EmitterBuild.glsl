#ifndef LIB_EMITTERBUILD_GLSL
#define LIB_EMITTERBUILD_GLSL

#include "/lib/Resources.glsl"

void binLight(ivec3 voxel, uint head, uint idx, float strength, vec3 color) {
    if (strength <= 1e-4 || maxOf(color) <= 0.0) return;
    uint address = voxelLinearIndex(voxel);
    if (atomicCompSwap(surfacePool.surfaces[address].primHead, head, head | 0x80000000u) != head) return;
    ivec3 cell = voxel / LIGHT_CELL_SIZE;
    uint id = emitterCellId(cell);
    uint slot = atomicAdd(lightList.cellCount[id], 1u);
    if (slot < LIGHT_CELL_CAP) {
        lightList.cellLights[emitterCellBase(id) + slot] = idx;
    }
    surfacePool.surfaces[address].primHead = head | ((slot < LIGHT_CELL_CAP ? slot + 1u : 0u) << 21u);
}

#endif
