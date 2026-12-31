#ifndef FX_LIB_WATER_SURFACE_GLSL
#define FX_LIB_WATER_SURFACE_GLSL

#include "/lib/history/GuideLayout.glsl"
#include "/lib/frame/Projection.glsl"

#include "/lib/translucency/TranslucentLayer.glsl"
#include "/lib/translucency/WaterVolume.glsl"
#include "/lib/translucency/TranslucentSSR.glsl"

float waterSampleFootprint(vec3 viewPos, vec3 eyeRay, vec3 geoNormal) {
    float pxStep = max(abs(gbufferProjectionInverse[0][0]) * texelSize().x,
                       abs(gbufferProjectionInverse[1][1]) * texelSize().y) * 2.0;
    float width = pxStep * (-viewPos.z) / max(abs(dot(eyeRay, geoNormal)), 0.05);
    return 1.0 - smoothstep(0.25, 2.0, width);
}

#ifndef STAGE_COMPUTE
// Position/w and 1/w are linear on the triangle. Sample the wave at the
// unjittered pixel centre; coverage and scene depth retain their AA samples.
vec3 waterSamplePosition(vec3 pos, out float detailWeight) {
    vec4 plane = vec4(pos, 1.0) * gl_FragCoord.w;
    vec4 dx = dFdx(plane);
    vec4 dy = dFdy(plane);
    #ifdef TAA_ENABLED
        vec2 jitter = currentTaaJitterPx();
        vec4 delta = dx * jitter.x + dy * jitter.y;
        // A pixel intersecting the horizon can have its centre above the plane.
        if (delta.w < -0.75 * plane.w) delta *= -0.75 * plane.w / delta.w;
        plane += delta;
        pos = plane.xyz / plane.w;
    #endif
    // Derivative of the perspective quotient, in blocks across one render pixel.
    // A zoomed view can still resolve a distant wave at full strength.
    float width = max(length(dx.xz - pos.xz * dx.w), length(dy.xz - pos.xz * dy.w)) / plane.w;
    detailWeight = 1.0 - smoothstep(0.25, 2.0, width);
    return pos;
}
#endif

vec3 waterSurfaceNormal(vec3 surface, vec3 geoNormal, vec3 toEye, float detailWeight) {
    vec3 eyeRay = normalize(surface - gbufferModelViewInverse[3].xyz);
    vec3 wavePos = evalWaterParallax(waterWorldPosition(surface), eyeRay, geoNormal.y, detailWeight);
    // Fade only the slope of the original waves. Keep some ripple in reflections
    // after the apparent displacement becomes smaller than a pixel.
    float slopeScale = mix(0.30, 1.0, detailWeight);
    return stabilizeWaterNormal(evalWaterNormal(wavePos, geoNormal, slopeScale), geoNormal, toEye);
}

#if !defined(SPECULAR_REFLECTIONS) || !defined(SPECULAR_SSR)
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

// From air, transmit the opaque colour already behind this pixel. Waves
// change its Fresnel weight and the reflected ray, never its screen position.
void waterLookingIn(vec3 pos, vec3 eyeRay, float path, WaterMedium medium, out vec3 T, out vec3 L) {
    waterSegment(pos, eyeRay, path >= 0.0 ? path : deepWaterDistance, 0.0, medium, T, L);
    if (path < 0.0) T = vec3(0.0);
}

// Screen and voxel hits already carry real radiance, even when it is black.
// Only the part of a miss without a visible sky can fall back to the water.
vec3 translucentReflectionSky(vec3 dir, bool mirror, float visibility, vec3 skyThroughput,
                              float screenWeight, out vec3 unresolved) {
    unresolved = (1.0 - screenWeight) * (1.0 - visibility) * skyThroughput;
    return skyThroughput * sampleReflectionSky(dir, mirror, true, visibility);
}

// The base water colour is L + T * background. Retain both terms for unresolved
// reflections, with local irradiance filling dark, optically thick water.
void composeWaterReflection(inout vec3 T, inout vec3 L, vec3 fresnel, vec3 reflected,
                            vec3 unresolved, vec3 localLight) {
    vec3 fallback = fresnel * unresolved;
    vec3 waterColor = max(L, (1.0 - T) * localLight);
    L = (1.0 - fresnel) * L + reflected + fallback * waterColor;
    T *= 1.0 - fresnel + fallback;
}

vec3 immersedRayColor(vec3 color, vec3 pos, vec3 dir, float dist, WaterMedium medium) {
    vec3 T, L;
    waterSegment(pos, dir, dist, 0.0, medium, T, L);
    return color * T + L;
}
#endif
