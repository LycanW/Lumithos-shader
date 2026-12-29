#ifndef FX_LIB_TRANSLUCENT_LAYER_GLSL
#define FX_LIB_TRANSLUCENT_LAYER_GLSL
#include "/fx/lib/Common.glsl"

// colortex8.rg stores the rounded depth and its residual. Zero marks an unwritten layer.
const float LAYER_DEPTH_SCALE = 2048.0;

vec2 packLayerDepth(float depth) {
    float scaled = max(depth, 1e-7) * LAYER_DEPTH_SCALE;
    float high = round(scaled);
    return vec2(high, scaled - high);
}

float unpackLayerDepth(vec2 depth) {
    return (depth.x + depth.y) * (1.0 / LAYER_DEPTH_SCALE);
}

// The background already contains the aerial contribution transmitted by the layer.
vec3 layerAerialPerspective(vec3 radiance, vec3 transmission, vec3 airT, vec3 airL) {
    return radiance * airT + airL * (1.0 - transmission);
}

vec4 packLayerRadiance(vec3 radiance, vec3 transmission) {
    return vec4(radiance, saturate(1.0 - luma(transmission)));
}

#endif
