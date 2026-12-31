#ifndef LUMI_LIGHTMAP_GLSL
#define LUMI_LIGHTMAP_GLSL

#include "/lib/core/Math.glsl"

float decodeLightmapChannel(float value) { return saturate((value - 8.0) / 232.0); }

vec2 smoothedEyeLightmap() {
    return saturate(vec2(eyeBrightnessSmooth) / 240.0);
}

// A channel at zero must not carry hand lighting from the previous location.
vec2 handLightmapAtEye(ivec2 current) {
    return smoothedEyeLightmap() * vec2(greaterThan(current, ivec2(0)));
}

#endif
