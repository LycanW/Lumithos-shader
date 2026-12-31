#ifndef LIB_TRANSLUCENT_SSR_GLSL
#define LIB_TRANSLUCENT_SSR_GLSL

#include "/lib/history/GuideLayout.glsl"
#include "/lib/frame/Projection.glsl"
#include "/lib/surface/SpecularResponse.glsl"

#include "/lib/sampling/SpecularTrace.glsl"
#include "/lib/history/SurfaceGuide.glsl"
#include "/lib/trace/ScreenReflectionTrace.glsl"
#include "/lib/compat/DistantDepth.glsl"
#include "/lib/translucency/WaterVolume.glsl"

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
#else
// Underwater boundary fallback when the main screen-space tracer is disabled.
bool waterBoundaryReceiver(vec3 view, vec3 dir, vec3 entryNormal, float estimate, out vec2 hitUV, out float hitDist) {
    ivec2 res = renderRes();
    vec3 viewDir = mat3(gbufferModelView) * dir;
    vec3 viewNormal = mat3(gbufferModelView) * entryNormal;
    float t = estimate;
    for (int i = 0; i < 3; ++i) {
        vec3 p = view + viewDir * t;
        if (p.z >= -near) break;
        vec2 uv = viewToScreen(p).xy;
        if (any(lessThan(uv, vec2(0.0))) || any(greaterThanEqual(uv, vec2(1.0)))) break;
        ivec2 px = ivec2(uv * vec2(res));
        vec4 guide = texelFetch(prevGuideTex, px + prevGuideOffset(frameCounter), 0);
        if (guide.w <= 0.0) break;
        vec2 center = (vec2(px) + 0.5) / vec2(res);
        vec3 cameraRay = screenToView(vec3(center, 0.5));
        vec3 toFace = screenGuideViewPosition(guide, cameraRay) - view;
        if (dot(toFace, viewNormal) >= -0.001) break;
        vec3 n = mat3(gbufferModelView) * lumiUnpackNormal16(uint(guide.x));
        float facing = -dot(viewDir, n);
        if (facing < 0.001) break;
        t = -dot(toFace, n) / facing;
        if (t <= 0.0 || t > deepWaterDistance) break;
        vec3 hit = view + viewDir * t;
        if (hit.z >= -near) break;
        vec2 at = viewToScreen(hit).xy * vec2(res);
        if (all(equal(floor(at), vec2(px)))) {
            hitUV = at / vec2(res);
            hitDist = t;
            return true;
        }
    }
    return false;
}
#endif
#endif
