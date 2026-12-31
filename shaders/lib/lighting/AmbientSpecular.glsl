#ifndef LUMI_AMBIENT_SPECULAR_GLSL
#define LUMI_AMBIENT_SPECULAR_GLSL

#include "/lib/environment/Atmosphere.glsl"
#include "/lib/lighting/RasterLighting.glsl"

// Incident radiance for surfaces without a traced reflection. Use the local
// irradiance for blocked directions and broad lobes. Only the hand can use the
// eye probe. The analytic GGX term already accounts for the sun and moon.
vec3 untracedSpecular(vec3 direction, float roughness, vec3 local, float skyLight,
                      float horizonVisibility, bool hand) {
    #ifdef LUMITHOS_END
        float skyVisibility = horizonVisibility;
    #elif defined(LUMITHOS_NETHER)
        float skyVisibility = 0.0;
    #else
        float skyVisibility = reflectionSkyVisibility(skyLight) * horizonVisibility
                            * smoothstep(-0.15, 0.20, direction.y);
    #endif
    #ifdef DIFFUSE_PATH_TRACING
        if (hand) {
            local = diffuseSkyForNormal(direction, IRRADIANCE_HAND);
            skyVisibility = skyVisForNormal(direction);
        }
    #endif
    float skyWeight = skyVisibility * (1.0 - roughness * roughness);
    if (skyWeight <= 0.0) return local;
    #ifdef LUMITHOS_END
        vec3 sky = detailedSky(direction);
    #else
        vec3 sky = diffuseSky(direction);
    #endif
    return mix(local, sky, skyWeight);
}

#endif
