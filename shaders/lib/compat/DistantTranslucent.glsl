#ifndef FX_LIB_DISTANT_TRANSLUCENT_GLSL
#define FX_LIB_DISTANT_TRANSLUCENT_GLSL

#include "/lib/core/Color.glsl"
#include "/lib/surface/Transmission.glsl"
#include "/lib/frame/Projection.glsl"

#include "/lib/compat/DistantDepth.glsl"
#include "/lib/translucency/TranslucentLayer.glsl"
#include "/lib/translucency/WaterVolume.glsl"
#include "/lib/lighting/RasterLighting.glsl"
#include "/lib/environment/Clouds.glsl"

#ifdef LOD_MOD_ACTIVE
bool nativeOccludesLayer(float nativeDepth, vec3 view) {
    return nativeDepth < 0.999999 && linearizeDepth(nativeDepth) <= -view.z;
}

// Prefer the native bottom. A missing bottom leaves the medium unbounded.
float distantWaterPath(sampler2D opaqueDepth, ivec2 px, vec2 nativeUV, float nativeDepth, vec3 view) {
    vec3 bottom;
    if (nativeDepth < 0.999999) {
        bottom = screenToView(vec3(nativeUV, nativeDepth));
    } else if (!distantViewAt(opaqueDepth, px, bottom)) {
        return -1.0;
    }
    return max(length(bottom) - length(view), 0.0);
}

struct DistantLayerLight {
    vec3 dir;
    vec3 direct;
    vec3 visibility;
};

DistantLayerLight distantLayerLight(vec3 worldPos, float skyLight) {
    DistantLayerLight light;
    light.dir = getShadowLightDir();
    light.direct = getDirectLightColor();
    #ifdef LUMITHOS_END
        light.visibility = vec3(1.0);
    #else
        light.visibility = vec3(smoothstep(0.42, 0.94, skyLight));
    #endif
    #if defined(VOLUMETRIC_CLOUDS) && defined(CLOUD_SHADOWS)
        light.visibility *= evalCloudShadow(worldPos, light.dir);
    #endif
    return light;
}

#if !defined(SPECULAR_REFLECTIONS) && defined(LUMITHOS_OVERWORLD)
void addDistantWaterGlint(DistantLayerLight light, vec3 geoNormal, vec3 N, vec3 eyeRay, inout vec3 radiance) {
    if (dot(geoNormal, light.dir) > 0.0 && dot(N, light.dir) > 0.0)
        radiance += light.direct * light.visibility * translucentSunGlint(N, -eyeRay, light.dir, vec3(0.02), 0.018, true);
}
#endif

void shadeDistantGlass(vec3 view, vec3 N, vec3 color, float alpha, vec2 lightmap,
                       DistantLayerLight light, out vec3 T, out vec3 L) {
    float coverage = saturate(alpha);
    T = (1.0 - coverage) * evalGlassTransmittance(color, coverage);
    L = coverage * srgbToLinear(color) * (rasterSkyLighting(N, lightmap.y)
      + rasterBlockLighting(lightmap.x)
      + INV_PI * max(dot(N, light.dir), 0.0) * light.direct * light.visibility);
    if (isEyeInWater == 1) immerseWaterLayer(view, T, L);
}

vec4 distantLayerRadiance(vec3 worldPos, vec3 eyeRay, float skyLight, vec3 L, vec3 T) {
    if (isEyeInWater == 0) {
        vec3 airT, airL;
        evalAerialPerspective(worldPos, eyeRay, skyLight, airT, airL);
        L = layerAerialPerspective(L, T, airT, airL);
    }
    return packLayerRadiance(L, T);
}
#endif
#endif
