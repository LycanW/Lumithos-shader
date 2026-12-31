#ifndef LUMI_SOURCE_BUDGET_GLSL
#define LUMI_SOURCE_BUDGET_GLSL
#include "/fx/lib/SceneGeo.glsl"
#include "/fx/lib/SceneCoverage.glsl"

// Only live from the end of shadow until publication. prepare2_d rebuilds
// the cell bounds in this same arena before any tracing pass reads them.
#ifdef SELECT_SCENE_SOURCES
layout(std430, binding = 9) coherent volatile restrict buffer SourceScratch {
#else
layout(std430, binding = 9) readonly restrict buffer SourceScratch {
#endif
    uvec2 rows[];
} scratch;

uint terrainSources() { return min(primPool.primCount, terrainPrimitiveCapacity()); }
uint faceSources() { return min(primPool.extendedFaces, FACE_RECORDS); }
#ifdef ENTITY_REFLECTIONS_ENABLED
uint entitySources() { return min(primPool.entityPrimCount, MAX_ENTITY_PRIMITIVES); }
uint sourceTexels(uint src) {
    uint dim = ENTITY_META(src, 0u);
    return (dim & 65535u) * (dim >> 16u);
}
#else
uint entitySources() { return 0u; }
#endif
#endif
