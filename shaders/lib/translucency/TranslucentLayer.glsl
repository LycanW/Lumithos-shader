#ifndef FX_LIB_TRANSLUCENT_LAYER_GLSL
#define FX_LIB_TRANSLUCENT_LAYER_GLSL
#include "/lib/core/Common.glsl"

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

// ONE, SRC_ALPHA stores (L + T * Lbehind, T * Tbehind) in each RG pair.
// The blend unit consumes the source alpha before storage into RG16F.
void writeLayerRGB(vec3 L, vec3 T, out vec4 r, out vec4 g, out vec4 b) {
    r = vec4(L.r, 0.0, 0.0, T.r);
    g = vec4(L.g, 0.0, 0.0, T.g);
    b = vec4(L.b, 0.0, 0.0, T.b);
}

void readLayerRGB(vec2 r, vec2 g, vec2 b, out vec3 L, out vec3 T) {
    L = vec3(r.x, g.x, b.x);
    T = vec3(r.y, g.y, b.y);
}

// The independent distant-water surface still carries a coverage flag.
vec4 packLayerRadiance(vec3 radiance, vec3 transmission) {
    return vec4(radiance, saturate(1.0 - luma(transmission)));
}

#endif
