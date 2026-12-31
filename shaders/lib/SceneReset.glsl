#ifndef LIB_SCENE_RESET_GLSL
#define LIB_SCENE_RESET_GLSL

#include "/lib/Resources.glsl"

void resetSurface(uint slot) {
    for (int f = 0; f < 6; ++f) surfacePool.surfaces[slot].face[f] = 0u;
    surfacePool.surfaces[slot].tintAndSky = 0u;
    surfacePool.surfaces[slot].primHead = PRIM_END;
}

void resetPrimitiveCounters() {
    primPool.primCount = 0u;
    primPool.entityPrimCount = 0u;
    primPool.extendedFaces = 0u;
    primPool.wideSources = 0u;
    primPool.terrainExtra = 0u;
    primPool.entityExtra = 0u;
    primPool.captureLoss = 0u;
    primPool.ordered = 0u;
    primPool.refused = 0u;
    primPool.reservedTexels = 0u;
    primPool.publishedFaces = 0u;
    primPool.admitted = uvec4(0u);
    #ifdef ENTITY_REFLECTIONS_ENABLED
        entityPool.texelCount = 0u;
        entityPool.heldLightMoments[0] = ivec4(0);
        entityPool.heldLightMoments[1] = ivec4(0);
    #endif
}

#ifdef ENTITY_REFLECTIONS_ENABLED
void resetEntityOccupancy(uint slot) {
    if (slot < ENTITY_BRICK_WORDS) ENTITY_BRICK_BITS(slot) = 0u;
}
#endif

#endif
