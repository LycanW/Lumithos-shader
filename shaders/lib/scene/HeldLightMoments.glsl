#ifndef LUMI_HELD_LIGHT_MOMENTS_GLSL
#define LUMI_HELD_LIGHT_MOMENTS_GLSL

#include "/lib/scene/EntityStorage.glsl"

#ifdef ENTITY_REFLECTIONS_ENABLED
// Captured fixed-point numerators and weight have the same scale.
#ifndef LUMI_READONLY_REFLECTION_GEOMETRY
void resetHeldLightMoments() {
    entityPool.heldLightMoments[0] = ivec4(0);
    entityPool.heldLightMoments[1] = ivec4(0);
}

void accumulateHeldLightMoment(uint hand, uint component, int value) {
    atomicAdd(entityPool.heldLightMoments[hand][component], value);
}
#endif

bool readHeldLightPosition(int hand, inout vec3 position) {
    ivec4 moment = entityPool.heldLightMoments[hand];
    if (moment.w <= 0) return false;
    position = vec3(moment.xyz) / float(moment.w);
    return true;
}
#endif

#endif
