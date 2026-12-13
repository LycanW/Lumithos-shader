vec3 waterLocalLighting(vec3 pos, vec3 normal) {
    return queryRadianceCache(pos + normal * 0.3, normal, 0u, false);
}

#if defined(SPECULAR_REFLECTIONS) && defined(SPECULAR_SSR) && !defined(TRANSLUCENT_ENTITY)
#define LUMI_AIR_SIDE_WATER

vec3 traceAirSideWaterReflection(vec3 origin, vec3 start, vec3 direction, vec3 surface,
                                 float roughness, ivec2 pixel, float skyLight, out vec3 unresolved) {
    unresolved = vec3(0.0);
    vec3 screenColor;
    float screenWeight = traceTranslucentSSR(start, mat3(gbufferModelView) * direction, true, screenColor);
    if (screenWeight >= 1.0) return screenColor;

    float hitDist;
    uint entityPose;
    vec3 skyThroughput;
    const int smoothSteps = 2 * VOXEL_RES_XZ + VOXEL_RES_Y;
    vec3 local = traceVoxelReflection(origin, direction, roughness, pixel, smoothSteps, hitDist, entityPose, skyThroughput);
    if (maxOf(skyThroughput) > 0.0) {
        local += translucentReflectionSky(direction, true, reflectionSkyVisibility(skyLight),
            skyThroughput, screenWeight, unresolved);
    }
    return mix(local, screenColor, screenWeight);
}

#include "/fx/lib/AirSideWaterSurface.glsl"
#endif
