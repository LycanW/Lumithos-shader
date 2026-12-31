#ifndef LIB_AIR_SIDE_WATER_SURFACE_GLSL
#define LIB_AIR_SIDE_WATER_SURFACE_GLSL

#include "/lib/surface/LabPBR.glsl"

#include "/fx/lib/TranslucentLayer.glsl"

void shadeAirSideWater(vec3 worldPosition, vec3 viewPosition, vec3 N, vec3 geoNormal, vec3 toEye,
                       float distanceToEye, float thickness, vec3 biomeColor, vec3 albedo,
                       vec3 fresnel, float skyLight, float blockEmission,
                       ivec2 pixel, out vec4 radiance, out vec4 transmission) {
    vec3 direction = reflect(-toEye, N);
    const float roughness = 0.018;
    const float f0 = 0.02;
    vec3 reflected = vec3(0.0);
    vec3 unresolved = vec3(1.0);
    if (min(dot(geoNormal, direction), dot(N, direction)) > 1e-4) {
        vec3 origin = makeCornerSafeRayOrigin(worldPosition, geoNormal, toEye, distanceToEye);
        vec3 start = viewPosition + mat3(gbufferModelView) * geoNormal * 0.04;
        vec3 result = traceAirSideWaterReflection(origin, start, direction, worldPosition, roughness, pixel, skyLight, unresolved);
        reflected = clamp(result, vec3(0.0), vec3(32.0)) * fresnel;
    }

    vec3 L, T;
    waterLookingIn(worldPosition, -toEye, thickness, waterMedium(biomeColor, skyLight), T, L);
    vec3 localLight = maxOf(unresolved) > 0.0 ? waterLocalLighting(worldPosition, geoNormal) : vec3(0.0);
    composeWaterReflection(T, L, fresnel, reflected, unresolved, localLight);
    float emission = surfaceEmission(0.0, blockEmission, f0, albedo);
    L += albedo * (emission * EMISSIVE_SCALE);
    L = max(L, vec3(0.0));
    T = clamp(T, vec3(0.0), vec3(1.0));
    if (isEyeInWater == 0) {
        vec3 apTrans, apInscatter;
        evalAerialPerspective(worldPosition, -toEye, skyLight, apTrans, apInscatter);
        L = layerAerialPerspective(L, T, apTrans, apInscatter);
    }
    if (any(isnan(L)) || any(isinf(L))) L = vec3(0.0);
    radiance = packLayerRadiance(L, T);
    transmission = vec4(T, 0.0);
}

void shadeAirSideWater(vec3 worldPosition, vec3 viewPosition, vec3 wavePosition, float waveDetail,
                       vec3 geoNormal, vec3 toEye, float distanceToEye, float thickness, vec3 biomeColor,
                       float skyLight, float blockEmission, ivec2 pixel, out vec4 radiance, out vec4 transmission) {
    vec3 N = waterSurfaceNormal(wavePosition, geoNormal, toEye, waveDetail);
    const float f0 = 0.02;
    vec3 albedo = srgbToLinear(biomeColor);
    vec3 fresnel = fresnelSchlick(evalLabPBRF0(f0, albedo), saturate(dot(N, toEye)));
    shadeAirSideWater(worldPosition, viewPosition, N, geoNormal, toEye, distanceToEye, thickness,
        biomeColor, albedo, fresnel, skyLight, blockEmission, pixel, radiance, transmission);
}
#endif
