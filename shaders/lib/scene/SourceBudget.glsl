#ifndef LUMI_SOURCE_BUDGET_GLSL
#define LUMI_SOURCE_BUDGET_GLSL
#include "/lib/scene/SceneGeo.glsl"
#include "/lib/scene/SceneCoverage.glsl"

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
#else
uint entitySources() { return 0u; }
#endif
#endif
