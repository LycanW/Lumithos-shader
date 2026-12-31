#ifndef LIB_BILINEAR_GLSL
#define LIB_BILINEAR_GLSL

#include "/lib/core/Math.glsl"

// Match bilinearWeights component order, with x varying fastest.
ivec2 bilinearCorner(int index) {
    return ivec2(index & 1, index >> 1);
}

// Clamp in tile space before adding the atlas offset.
void fetchBilinearCorners(sampler2D tex, ivec2 base, ivec2 origin, ivec2 size,
                          out vec4 t00, out vec4 t10, out vec4 t01, out vec4 t11) {
    ivec2 last = size - 1;
    t00 = texelFetch(tex, origin + clamp(base + bilinearCorner(0), ivec2(0), last), 0);
    t10 = texelFetch(tex, origin + clamp(base + bilinearCorner(1), ivec2(0), last), 0);
    t01 = texelFetch(tex, origin + clamp(base + bilinearCorner(2), ivec2(0), last), 0);
    t11 = texelFetch(tex, origin + clamp(base + bilinearCorner(3), ivec2(0), last), 0);
}

// Integer positions are texel centres.
vec4 sampleBilinearRect(sampler2D tex, vec2 pos, ivec2 origin, ivec2 size) {
    ivec2 base = ivec2(floor(pos));
    vec2 f = pos - vec2(base);
    vec4 t00, t10, t01, t11;
    fetchBilinearCorners(tex, base, origin, size, t00, t10, t01, t11);
    return mix(mix(t00, t10, f.x), mix(t01, t11, f.x), f.y);
}

#endif
