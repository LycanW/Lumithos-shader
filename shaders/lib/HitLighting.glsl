#ifndef LIB_HIT_LIGHTING_GLSL
#define LIB_HIT_LIGHTING_GLSL

#include "/lib/EmitterContribution.glsl"
#include "/fx/lib/SkyShadow.glsl"
#include "/fx/lib/SurfaceLighting.glsl"

// Cache rays share one atmospheric lookup across the update loop. Other paths
// keep the lookup inside the front-facing branch. The choice is static.
vec3 evaluateHitDirect(TraceHit hit, vec3 rayDir, vec3 lightDir,
                       const bool reuseColor, vec3 sharedColor) {
    float nl = max(dot(hit.normal, lightDir), 0.0);
    if (nl > 0.0) {
        vec3 visibility = sampleShadowFastRay(hit.worldPos, hit.normal, rayDir);
        vec3 color = reuseColor ? sharedColor : getDirectLightColor();
        return color * (nl * visibility);
    }
    return vec3(0.0);
}

vec3 evaluateHitDirect(TraceHit hit, vec3 rayDir, vec3 lightDir) {
    return evaluateHitDirect(hit, rayDir, lightDir, false, vec3(0.0));
}

// Local outgoing radiance only. The caller owns the cache sampling policy,
// ray throughput, PDF correction and any miss/sky handling.
vec3 evaluateDiffuseHit(TraceHit hit, vec3 rayDir, vec3 receiver, vec3 receiverNormal,
                        vec3 lightDir, vec3 direct, vec3 cached) {
    vec3 emitted = indirectHitEmission(hit, receiver, receiverNormal);
    return emitted + secondaryHitLighting(hit, rayDir, lightDir, direct, cached, false);
}

#endif
