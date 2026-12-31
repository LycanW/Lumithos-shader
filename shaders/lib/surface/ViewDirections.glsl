#ifndef LUMI_VIEW_DIRECTIONS_GLSL
#define LUMI_VIEW_DIRECTIONS_GLSL

#include "/lib/core/Math.glsl"

vec3 surfaceToEye(vec3 eyeToSurface, out float eyeDistance) {
    eyeDistance = length(eyeToSurface);
    return -eyeToSurface / max(eyeDistance, 1e-4);
}

// Prevent steep normal-map bevels from facing away from the camera while leaving
// flat geometric grazing angles (shadeNormal == geoNormal) 100% optically untouched.
vec3 fixGrazingShadeNormal(vec3 shadeNormal, vec3 geoNormal, vec3 viewDir) {
    float geoNdotV = max(dot(geoNormal, viewDir), 0.0);
    float rawNdotV = dot(shadeNormal, viewDir);
    float minNdotV = min(0.05, max(geoNdotV * 0.5, 1e-4));
    if (rawNdotV < minNdotV) {
        if (geoNdotV > minNdotV) {
            float t = saturate((minNdotV - rawNdotV) / max(geoNdotV - rawNdotV, 1e-4));
            shadeNormal = normalize(mix(shadeNormal, geoNormal, t));
        } else {
            shadeNormal = normalize(shadeNormal + viewDir * (minNdotV - rawNdotV));
        }
    }
    return shadeNormal;
}

// Lift normal-mapped/rough reflection rays that dip below the macro plane back above geoNormal,
// scaling the threshold with geoNdotV so flat grazing mirrors never bend upward at distance.
vec3 clampReflectionAboveGeo(vec3 reflDir, vec3 geoNormal, vec3 viewDir) {
    float geoNdotV = max(dot(geoNormal, viewDir), 0.0);
    float minGdotL = min(0.02, max(geoNdotV * 0.5, 1e-4));
    float gdotL = dot(reflDir, geoNormal);
    if (gdotL < minGdotL) {
        reflDir = normalize(reflDir + geoNormal * (minGdotL - gdotL));
    }
    return reflDir;
}

#endif
