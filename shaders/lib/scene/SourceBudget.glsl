#ifndef LUMI_SOURCE_BUDGET_GLSL
#define LUMI_SOURCE_BUDGET_GLSL
#include "/lib/scene/SceneGeo.glsl"
#include "/lib/scene/SceneCoverage.glsl"

#define LUMI_SCRATCH_SOURCE_ROWS
#include "/lib/scene/SceneScratch.glsl"

uint terrainSources() { return min(primPool.primCount, terrainPrimitiveCapacity()); }
uint faceSources() { return min(primPool.extendedFaces, FACE_RECORDS); }
#ifdef ENTITY_REFLECTIONS_ENABLED
uint entitySources() { return min(primPool.entityPrimCount, MAX_ENTITY_PRIMITIVES); }
#else
uint entitySources() { return 0u; }
#endif
#endif
