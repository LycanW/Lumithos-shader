#ifndef FX_LIB_MATH_GLSL
#define FX_LIB_MATH_GLSL

// Pure GLSL. All inputs are explicit and no host declarations are required.
#define PI      3.14159265359
#define TWO_PI  6.28318530718
#define HALF_PI 1.57079632679
#define INV_PI  0.31830988618

float saturate(float x) { return clamp(x, 0.0, 1.0); }
vec2  saturate(vec2 x)  { return clamp(x, 0.0, 1.0); }
vec3  saturate(vec3 x)  { return clamp(x, 0.0, 1.0); }
vec4  saturate(vec4 x)  { return clamp(x, 0.0, 1.0); }

float maxOf(vec2 v)     { return max(v.x, v.y); }
float maxOf(vec3 v)     { return max(v.x, max(v.y, v.z)); }
float maxOf(vec4 v)     { return max(maxOf(v.xy), maxOf(v.zw)); }
float minOf(vec2 v)     { return min(v.x, v.y); }
float minOf(vec3 v)     { return min(v.x, min(v.y, v.z)); }
float minOf(vec4 v)     { return min(minOf(v.xy), minOf(v.zw)); }

// Inverse of mix(a, b, t) for a != b. Reversed ranges and extrapolation are valid.
float inverseLerp(float a, float b, float x) {
    return (x - a) / (b - a);
}

float remap(vec2 source, vec2 target, float x) {
    return mix(target.x, target.y, inverseLerp(source.x, source.y, x));
}

// Positive angles rotate +X toward +Y, in radians.
vec2 rotate2D(vec2 v, float angle) {
    float c = cos(angle), s = sin(angle);
    return mat2(c, s, -s, c) * v;
}

// Quintic interpolation on the unit interval, without clamping.
vec2 quinticFade(vec2 f) { return f * f * f * (f * (f * 6.0 - 15.0) + 10.0); }

// Each corner component selects the lower (0) or upper (1) endpoint.
vec2 bilinearAxisWeights(vec2 f, ivec2 corner) {
    return mix(1.0 - f, f, vec2(corner));
}

float bilinearTapWeight(vec2 f, ivec2 corner) {
    vec2 axis = bilinearAxisWeights(f, corner);
    return axis.x * axis.y;
}

// Corner order: (0,0), (1,0), (0,1), (1,1).
vec4 bilinearWeights(vec2 f) {
    return vec4((1.0 - f.x) * (1.0 - f.y), f.x * (1.0 - f.y),
                (1.0 - f.x) * f.y, f.x * f.y);
}

// Orthonormal basis for a unit vector n (Duff et al. 2017).
mat3 buildTBN(vec3 n) {
    float s = n.z >= 0.0 ? 1.0 : -1.0;
    float a = -1.0 / (s + n.z);
    float b = n.x * n.y * a;
    vec3 t = vec3(1.0 + s * n.x * n.x * a, s * b, -s * n.x);
    vec3 bi = vec3(b, s + n.y * n.y * a, -n.y);
    return mat3(t, bi, n);
}

#endif
