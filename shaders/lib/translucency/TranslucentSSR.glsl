#ifndef LIB_TRANSLUCENT_SSR_GLSL
#define LIB_TRANSLUCENT_SSR_GLSL

#include "/lib/history/GuideLayout.glsl"
#include "/lib/frame/Projection.glsl"
#include "/lib/surface/SpecularResponse.glsl"

#include "/lib/sampling/SpecularTrace.glsl"
#include "/lib/history/SurfaceGuide.glsl"
#include "/lib/environment/MirrorSky.glsl"
#include "/lib/compat/DistantDepth.glsl"

#if defined(SPECULAR_REFLECTIONS) && defined(SPECULAR_SSR)
layout(rgba16f) uniform readonly image2D colorimg0;

vec3 opaqueRadianceTexel(ivec2 px) { return imageLoad(colorimg0, px).rgb; }
#include "/lib/surface/OpaqueSurfaceFilter.glsl"

float traceTranslucentSSR(vec3 viewPos, vec3 viewR, bool voxelFallback, out vec3 hitCol, out float hitDist) {
    hitCol = vec3(0.0);
    ScreenReflectionHit hit = traceScreenPyramid(viewPos, viewR, ivec2(-1), 0.08, false);
    hitDist = hit.distance;
    if (hit.error >= 1.0) return 0.0;
    vec2 res = screenSize();
    vec4 guide = texelFetch(prevGuideTex, hit.pixel + prevGuideOffset(frameCounter), 0);
    #if SPECULAR_BOUNCES > 1
        bool directional = guide.z < SPECULAR_ROUGH_CUTOFF || historyHasGloss(guide);
    #else
        bool directional = usesMirrorDirection(guide.z);
    #endif
    if (voxelFallback && directional) {
        vec3 eyeRay = screenToView(vec3((vec2(hit.pixel) + 0.5) / res, 0.5));
        vec3 surface = screenGuideViewPosition(guide, eyeRay);
        vec3 normal = mat3(gbufferModelView) * lumiUnpackNormal16(uint(guide.x));
        if (dot(normal, surface) > 0.0) normal = -normal;
        vec3 hitWorld = viewToWorld(surface - normal * 0.004);
        if (hasReflectionVoxel(worldToVoxelCell(hitWorld))) return 0.0;
    }
    bool limitEmission = beyondEmitterRange(hitDist);
    return sampleScreenReflection(hit, viewPos, viewR, voxelFallback, limitEmission, hitCol);
}

float traceTranslucentSSR(vec3 viewPos, vec3 viewR, bool voxelFallback, out vec3 hitCol) {
    float hitDist;
    return traceTranslucentSSR(viewPos, viewR, voxelFallback, hitCol, hitDist);
}

float traceTranslucentSSR(vec3 viewPos, vec3 viewR, out vec3 hitCol, out float hitDist) {
    return traceTranslucentSSR(viewPos, viewR, false, hitCol, hitDist);
}

float traceTranslucentSSR(vec3 viewPos, vec3 viewR, out vec3 hitCol) {
    return traceTranslucentSSR(viewPos, viewR, false, hitCol);
}
#endif
#endif
