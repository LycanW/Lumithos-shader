#ifndef LUMI_SHADOW_PROJECTION_GLSL
#define LUMI_SHADOW_PROJECTION_GLSL

// ---- Shadow Space Distortion (adaptive radial focus preserves near texel density up to 320m) ----
float shadowDistortBias() {
    return clamp(24.0 / shadowDistance, 0.10, 0.15);
}

float shadowDistortFactor(vec2 xy) {
    float b = shadowDistortBias();
    return (1.0 - b) * length(xy) + b;
}

vec2 distortShadowXY(vec2 xy) {
    return xy / shadowDistortFactor(xy);
}

#endif
