#ifndef LUMI_EYE_LIGHTMAP_GLSL
#define LUMI_EYE_LIGHTMAP_GLSL

vec2 smoothedEyeLightmap() {
    return saturate(vec2(eyeBrightnessSmooth) / 240.0);
}

// A channel at zero must not carry hand lighting from the previous location.
vec2 handLightmapAtEye(ivec2 current) {
    return smoothedEyeLightmap() * vec2(greaterThan(current, ivec2(0)));
}

#endif
