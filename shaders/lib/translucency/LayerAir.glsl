#ifndef LUMI_LAYER_AIR_GLSL
#define LUMI_LAYER_AIR_GLSL

#include "/lib/translucency/TranslucentLayer.glsl"
#include "/lib/environment/DimensionEnvironment.glsl"
#include "/lib/environment/TerrainFog.glsl"

// The transmission in the RGB blend already attenuates the whole background.
// (1-G) * L restores just the air between the eye and this layer.
vec3 worldLayerRadiance(ivec2 px, vec3 view, vec3 radiance, vec3 transmission) {
    if (isEyeInWater != 0) return radiance;
    #ifdef LUMI_AIR_PATH
        AirPath air = airToDepth(px, length(view), false, vec4(0.0, 0.0, 0.0, 1.0), false);
        return layerAerialPerspective(radiance, transmission, air.T, air.L);
    #elif defined(AERIAL_PERSPECTIVE) && !defined(LUMITHOS_OVERWORLD)
        vec3 trans, scatter;
        evalDimensionFog(viewToWorld(view), normalize(mat3(gbufferModelViewInverse) * view), trans, scatter);
        return layerAerialPerspective(radiance, transmission, trans, scatter);
    #else
        return radiance;
    #endif
}

#endif
