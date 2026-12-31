#ifndef LUMI_CONTACT_SHADOWS_GLSL
#define LUMI_CONTACT_SHADOWS_GLSL

#include "/lib/frame/Projection.glsl"
#include "/lib/surface/GBufferEncoding.glsl"
#include "/lib/compat/DistantDepth.glsl"

// Both contact shadows interpolate clip XY and linear eye depth along a clipped ray.
struct ContactRay {
    vec3 start;
    vec3 delta;
    float distanceToEnd;
};

const float CONTACT_NEAR = 0.15;

float contactPixelSize(float viewZ, out vec2 projScale) {
    projScale = vec2(gbufferProjection[0][0], gbufferProjection[1][1]);
    vec2 invRes = texelSize();
    return 2.0 * viewZ * max(invRes.x / max(abs(projScale.x), 1e-4), invRes.y / max(abs(projScale.y), 1e-4));
}

vec3 contactClip(vec3 view, vec2 projScale) {
    return vec3(projScale * view.xy + gbufferProjection[2].xy * view.z, -view.z);
}

bool projectContactRay(vec3 startView, vec3 endView, vec2 projScale, out ContactRay ray) {
    if (-endView.z < CONTACT_NEAR) {
        float tClamp = saturate((startView.z + CONTACT_NEAR) / min(startView.z - endView.z, -1e-4));
        endView = mix(startView, endView, tClamp);
    }
    ray.distanceToEnd = length(endView - startView);
    if (ray.distanceToEnd <= 1e-3) return false;
    ray.start = contactClip(startView, projScale);
    ray.delta = contactClip(endView, projScale) - ray.start;
    return true;
}

bool contactShadowPixel(ContactRay ray, float t, vec2 res, out vec3 sampleClip, out ivec2 q) {
    sampleClip = ray.start + ray.delta * t;
    if (sampleClip.z <= CONTACT_NEAR) return false;
    vec2 uv = (sampleClip.xy / sampleClip.z) * 0.5 + 0.5;
    #ifdef TAA_ENABLED
        uv += currentTaaJitterNdc() * 0.5;
    #endif
    if (any(lessThan(uv, vec2(0.001))) || any(greaterThanEqual(uv, vec2(0.999)))) return false;
    q = ivec2(uv * res);
    return true;
}

bool nativeContactDepth(ivec2 q, out float viewZ) {
    float depth = texelFetch(depthtex1, q, 0).r;
    if (depth >= 0.999999) return false;
    viewZ = linearizeDepth(depth);
    return true;
}

bool accumulateContactOcclusion(float depthDiff, float penumbra, float thickness, inout float maxOcc) {
    float frontOcc = smoothstep(0.0, penumbra, depthDiff);
    float backFade = 1.0 - smoothstep(thickness * 0.55, thickness, depthDiff);
    maxOcc = max(maxOcc, frontOcc * backFade);
    return maxOcc > 0.99;
}

// Perspective-exact clip-space depth contact shadow for held-item dynamic lights:
// - Interpolates homogeneous clip coordinates (sampleClip.z == exact linear view depth) to avoid
//   non-linear NDC depth self-intersection on front-facing close surfaces.
// - Uses pixel-world-size grazing bias, near-plane ray clamping, cubic contact-concentrated steps,
//   and smooth front-penumbra / back-thickness occlusion (ignoring the hand holding the light).
float traceHeldLightShadow(vec3 viewPos, vec3 viewGeoN, vec3 lightViewPos, vec3 viewLightDir, bool isOriginHand, float noise) {
    float viewZ = -viewPos.z;
    vec2 projScale;
    float pixelWorldSize = contactPixelSize(viewZ, projScale);
    float geoNdotL = saturate(dot(viewGeoN, viewLightDir));

    vec3 startView = viewPos
        + viewGeoN * min(pixelWorldSize * (0.9 + 1.0 / max(geoNdotL, 0.15)), 0.08)
        + viewLightDir * min(pixelWorldSize * 1.0, 0.04);

    ContactRay ray;
    if (!projectContactRay(startView, lightViewPos, projScale, ray)) return 1.0;

    const int STEPS = 16;
    const float invSamples = 1.0 / float(STEPS);
    vec2 res = screenSize();
    float maxOcc = 0.0;

    for (int i = 0; i < STEPS; ++i) {
        float u = (float(i) + noise) * invSamples;
        float t = u * (0.10 + u * (0.30 + 0.60 * u));

        vec3 sampleClip;
        ivec2 q;
        if (!contactShadowPixel(ray, t, res, sampleClip, q)) break;
        float sampleViewZ;
        if (!nativeContactDepth(q, sampleViewZ)) continue;
        float depthDiff = sampleClip.z - sampleViewZ;
        if (depthDiff > 0.0) {
            uint w1 = texelFetch(colortex1, q, 0).g;
            bool isHandSample = gBufferIsHand(w1);
            // Ignore the hand holding this light source while keeping the opposite hand as a caster.
            if (isHandSample && sampleClip.x * lightViewPos.x > 0.0) continue;

            float travelDist = ray.distanceToEnd * t;
            float stepZ = abs(ray.delta.z) * (0.10 + u * (0.60 + 1.80 * u)) * invSamples;
            float penumbra;
            float thickness;
            if (isOriginHand) {
                penumbra  = max(pixelWorldSize * 2.0, 0.006 + travelDist * 0.05);
                thickness = clamp(0.10 + travelDist * 0.50 + stepZ * 1.5, 0.10, 0.55);
            } else if (isHandSample) {
                penumbra  = max(pixelWorldSize * 2.0, 0.015 + travelDist * 0.06);
                thickness = clamp(0.20 + travelDist * 0.50 + stepZ * 1.5, 0.20, 0.80);
            } else {
                penumbra  = max(pixelWorldSize * 2.5, 0.008 + travelDist * 0.07);
                thickness = clamp(0.15 + travelDist * 0.65 + stepZ * 2.2, 0.15, 2.40);
            }

            if (accumulateContactOcclusion(depthDiff, penumbra, thickness, maxOcc)) break;
        }
    }

    return 1.0 - 0.82 * maxOcc;
}

// Perspective-exact clip-space Screen-Space Sun Shadow (Contact + Distant Auto-Extension):
// - Inside shadowDistance (shadowCoverage ~ 1): tight contact shadow plugs thin-geometry bias leaks.
// - Beyond shadowDistance (shadowCoverage -> 0): ray length automatically extends to 12..80 blocks so
//   distant mountains, builds, and forests cast continuous directional sun shadows with zero range ring!
float traceSunScreenSpaceShadow(vec3 viewPos, vec3 viewGeoN, vec3 viewLightDir, float shadowCoverage, bool isOriginHand, bool isFoliage, float noise) {
    if (isOriginHand) return 1.0;

    float viewZ = -viewPos.z;
    vec2 projScale;
    float pixelWorldSize = contactPixelSize(viewZ, projScale);
    float geoNdotL = saturate(dot(viewGeoN, viewLightDir));

    float nearLen = isFoliage ? clamp(0.22 + sqrt(viewZ) * 0.06, 0.22, 0.85) : clamp(0.16 + sqrt(viewZ) * 0.07, 0.16, 1.10);
    float farLen  = clamp(viewZ * 0.35, 12.0, 84.0);
    float rayLen  = mix(farLen, nearLen, shadowCoverage);

    vec3 startView = viewPos
        + viewGeoN * min(pixelWorldSize * (1.2 + 1.2 / max(geoNdotL, 0.15)), 0.14 + 0.0035 * viewZ)
        + viewLightDir * min(pixelWorldSize * 1.2, 0.08 + 0.002 * viewZ);

    ContactRay ray;
    if (!projectContactRay(startView, startView + viewLightDir * rayLen, projScale, ray)) return 1.0;

    const int STEPS = 10;
    const float invSamples = 1.0 / float(STEPS);
    vec2 res = screenSize();
    float maxOcc = 0.0;

    for (int i = 0; i < STEPS; ++i) {
        float u = (float(i) + noise) * invSamples;
        float t = u * (0.12 + u * (0.33 + 0.55 * u));

        vec3 sampleClip;
        ivec2 q;
        if (!contactShadowPixel(ray, t, res, sampleClip, q)) break;
        float sampleViewZ;
        #ifdef LOD_MOD_ACTIVE
            vec3 sampledView;
            if (!opaqueSceneView(q, sampledView)) continue;
            sampleViewZ = -sampledView.z;
        #else
            if (!nativeContactDepth(q, sampleViewZ)) continue;
        #endif
        float depthDiff = sampleClip.z - sampleViewZ;
        if (depthDiff > 0.0) {
            if (sampleViewZ < 2.5) {
                uint w1 = texelFetch(colortex1, q, 0).g;
                if (gBufferIsHand(w1)) continue; // never let first-person hand shadow the world
            }

            float travelDist = ray.distanceToEnd * t;
            float stepZ = abs(ray.delta.z) * (0.12 + u * (0.66 + 1.65 * u)) * invSamples;
            float penumbra  = max(pixelWorldSize * 2.2, 0.010 + travelDist * 0.055);
            float maxThick  = mix(max(3.5, viewZ * 0.12), 1.2, shadowCoverage);
            float thickness = clamp(0.14 + travelDist * 0.45 + stepZ * 2.0, 0.14, maxThick);

            if (accumulateContactOcclusion(depthDiff, penumbra, thickness, maxOcc)) break;
        }
    }

    float occStrength = isFoliage ? 0.80 : 1.0;
    return 1.0 - occStrength * maxOcc;
}

#endif
