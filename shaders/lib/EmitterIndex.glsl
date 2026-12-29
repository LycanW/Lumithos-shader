#ifndef LIB_EMITTER_INDEX_GLSL
#define LIB_EMITTER_INDEX_GLSL

#include "/lib/EmitterStorage.glsl"

bool findEmitter(ivec3 voxel, out uint index) {
    uint ref = emitterReference(voxelLinearIndex(voxel));
    index = ref - 1u; // An absent reference maps to EMITTER_INVALID_INDEX.
    return ref != 0u;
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

float emitterCellBoxDist2(ivec3 cell, vec3 pMin, vec3 pMax) {
    vec3 cLo = vec3(cell * LIGHT_CELL_SIZE);
    vec3 cHi = cLo + float(LIGHT_CELL_SIZE);
    vec3 gap = max(max(cLo - pMax, pMin - cHi), vec3(0.0));
    return dot(gap, gap);
}

float emitterCellWeight(uint cellId, ivec3 cell, vec3 pMin, vec3 pMax) {
    float flux = uintBitsToFloat(lightList.cellMeta[cellId].z);
    if (flux <= 0.0) return 0.0;
    return flux / (emitterCellBoxDist2(cell, pMin, pMax) + 1.0);
}

float lightProbability(uint compactIdx, uint base, float totalFlux) {
    float lower = (compactIdx == base) ? 0.0 : lightList.compactCdf[compactIdx - 1u];
    return max(lightList.compactCdf[compactIdx] - lower, 0.0) / totalFlux;
}

// Binary search an inclusive flux CDF stored in lightList.compactCdf[base .. base + count - 1].
uint sampleLightInCell(uint cellId, float u, out float outLightProb) {
    uvec4 meta = lightList.cellMeta[cellId];
    float totalFlux = uintBitsToFloat(meta.z);
    if (meta.y == 0u || totalFlux <= 0.0) {
        outLightProb = 0.0;
        return EMITTER_INVALID_INDEX;
    }
    uint lo = meta.x;
    uint hi = meta.x + meta.y - 1u;
    float draw = clamp(u, 0.0, 0.99999994) * totalFlux;
    while (lo < hi) {
        uint mid = (lo + hi) >> 1u;
        if (draw < lightList.compactCdf[mid]) hi = mid;
        else lo = mid + 1u;
    }
    outLightProb = lightProbability(lo, meta.x, totalFlux);
    return lo;
}

#endif
