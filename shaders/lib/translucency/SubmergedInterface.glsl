#ifndef LUMI_SUBMERGED_INTERFACE_GLSL
#define LUMI_SUBMERGED_INTERFACE_GLSL
#include "/lib/translucency/WaterSurface.glsl"
#include "/lib/sampling/SpecularTrace.glsl"
#include "/lib/environment/MirrorSky.glsl"
#include "/lib/translucency/TranslucentSSR.glsl"

// At a submerged interface, only the ray transmitted into air can see the sky.
vec3 waterBoundaryRay(vec3 pos, vec3 side, vec3 dir, bool submergedRay, float skyLight, bool useVoxels, ivec2 px, WaterMedium medium) {
    vec3 start = pos + 0.04 * side;
    vec3 view = (gbufferModelView * vec4(start, 1.0)).xyz;
    vec3 screenCol = vec3(0.0);
    float weight = 0.0, screenDist = 0.0;
    #if defined(SPECULAR_REFLECTIONS) && defined(SPECULAR_SSR)
        weight = traceTranslucentSSR(view, mat3(gbufferModelView) * dir, useVoxels, screenCol, screenDist);
    #else
        vec2 uv;
        if (waterBoundaryReceiver(view, dir, -side, 12.0, uv, screenDist)) {
            screenCol = texelFetch(colortex0, ivec2(uv * screenSize()), 0).rgb;
            weight = 1.0;
        }
    #endif
    if (submergedRay && weight > 0.0) screenCol = immersedRayColor(screenCol, pos, dir, screenDist, medium);
    if (weight >= 1.0) return screenCol;

    vec3 local = vec3(0.0);
    ReflectionExit sky = untracedReflectionExit(skyLight);
    float hitDist = deepWaterDistance;
    #ifdef SPECULAR_REFLECTIONS
        if (useVoxels && inVoxelBounds(worldToVoxelCell(start))) {
            uint pose;
            local = traceLayerReflection(start, dir, 0.018, px, vec3(1.0), skyLight, !submergedRay,
                                         hitDist, pose, sky);
            if (hitDist <= 0.0 || hitDist >= 65504.0) hitDist = deepWaterDistance;
        }
    #endif
    if (submergedRay) local = immersedRayColor(local, pos, dir, hitDist, medium);
    else if (maxOf(sky.throughput) > 0.0)
        local += sky.throughput * sampleReflectionSky(dir, true, true, sky.visibility);
    return mix(local, screenCol, weight);
}

vec3 waterLookingOut(vec3 pos, vec3 view, vec3 eyeRay, vec3 normal, vec3 geoNormal, float skyLight, bool useVoxels, ivec2 px) {
    WaterMedium medium = cameraWaterMedium();
    float F = evalSnellInternalFresnel(saturate(dot(-eyeRay, normal)));
    // Total internal reflection leaves only the ray that stays in water.
    int rayCount = F < 1.0 ? 2 : 1;
    vec3 boundary = vec3(0.0);
    for (int i = min(frameCounter, 0); i < rayCount; ++i) {
        bool reflected = i == 0;
        vec3 dir = reflected ? reflect(eyeRay, normal) : refract(eyeRay, normal, WATER_IOR);
        vec3 side = reflected ? geoNormal : -geoNormal;
        vec3 color = waterBoundaryRay(pos, side, dir, reflected, skyLight, useVoxels, px, medium);
        boundary = reflected ? color : mix(color, boundary, F);
    }

    vec3 T, L;
    vec3 eye = gbufferModelViewInverse[3].xyz;
    float depth = geoNormal.y < -0.5 ? max(pos.y - eye.y, 0.0) : 0.0;
    waterSegment(eye, eyeRay, length(view), depth, medium, T, L);
    return boundary * T + L;
}

vec3 waterLookingOut(vec3 pos, vec3 view, vec3 eyeRay, vec3 normal, vec3 geoNormal, float skyLight) {
    return waterLookingOut(pos, view, eyeRay, normal, geoNormal, skyLight, false, ivec2(0));
}
#endif
