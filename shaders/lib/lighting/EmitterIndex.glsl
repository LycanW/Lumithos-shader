#ifndef LIB_EMITTER_INDEX_GLSL
#define LIB_EMITTER_INDEX_GLSL

#include "/lib/lighting/EmitterStorage.glsl"

bool findEmitter(ivec3 voxel, out uint index) {
    uint ref = emitterReference(voxelLinearIndex(voxel));
    index = ref - 1u; // An absent reference maps to EMITTER_INVALID_INDEX.
    return ref != 0u;
}

bool lumResolveEmitterKey(uint key, out uint rawIdx) {
    ivec3 v = decodeWorldVoxelKey(key);
    return inVoxelBounds(v) && findEmitter(v, rawIdx);
}

void emitterCellBounds(vec3 pMin, vec3 pMax, out ivec3 cMin, out ivec3 cMax) {
    vec3 invCell = vec3(1.0 / float(LIGHT_CELL_SIZE));
    ivec3 maxCell = ivec3(LIGHT_CELL_XZ - 1, LIGHT_CELL_Y - 1, LIGHT_CELL_XZ - 1);
    cMin = clamp(ivec3(floor((pMin - LOCAL_LIGHT_MAX_REACH) * invCell)), ivec3(0), maxCell);
    cMax = clamp(ivec3(floor((pMax + LOCAL_LIGHT_MAX_REACH) * invCell)), ivec3(0), maxCell);
}

// Each X row fits in one word. Removing its low bit visits populated cells
// in the same order as an ascending X loop, including on the clipped edges.
uint emitterColumns(int first, int last) {
    return (2u << uint(last)) - (1u << uint(first));
}

uint emitterRow(int y, int z, uint columns) {
    return lightList.cellMeta[y * LIGHT_CELL_XZ + z].w & columns;
}

#endif
