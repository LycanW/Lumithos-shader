#ifndef LIB_EMITTER_BUILD_GLSL
#define LIB_EMITTER_BUILD_GLSL

#include "/lib/lighting/EmitterStorage.glsl"

void binLight(ivec3 voxel, uint head, uint idx, float reach, float flux) {
    if (flux <= 0.0 || reach <= 0.0) return;
    // Capture already deduplicated this voxel. Only its owning candidate
    // publishes a reference, and only after emission has been validated.
    uint id = emitterCellId(voxel / LIGHT_CELL_SIZE);
    uint rank = atomicAdd(lightList.cellMeta[id].y, 1u);
    lightList.pending[idx] = emitterTicket(id, rank);

    uint address = voxelLinearIndex(voxel);
    uvec2 ref = encodeEmitterReference(idx);
    surfacePool.surfaces[address].primHead = head | ref.x;
    surfacePool.surfaces[address].tintAndSky |= ref.y;
}

#endif
