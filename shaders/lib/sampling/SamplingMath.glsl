#ifndef LIB_LUMISTRAL_COMMON_GLSL
#define LIB_LUMISTRAL_COMMON_GLSL

#include "/lib/surface/GGX.glsl"

// Surface, RNG and BSDF math shared by paths with and without the light grid.
struct LumSurface {
    vec3 albedo;
    vec3 n;
    vec3 geometric;
    float rough;
    float metal;
    float f0Raw;
    vec3 f0;
    float ao;
    vec3 emission;
};

// Simple deterministic 32-bit mixing, same family as Luminolith's mixBits.
uint lumMixBits(uint x) {
    x ^= x >> 16u; x *= 0x7feb352du;
    x ^= x >> 15u; x *= 0x846ca68bu;
    return x ^ (x >> 16u);
}

const uint LUM_RNG_STEP = 0x9e3779b9u;

float lumRand(inout uint rng) {
    rng += LUM_RNG_STEP;
    return float(lumMixBits(rng) >> 8u) * (1.0 / 16777216.0);
}

float lumGgxD(float nh, float a) {
    float a2 = a * a;
    float d = (nh * nh) * (a2 - 1.0) + 1.0;
    return a2 / max(PI * d * d, 1e-12);
}

float lumPdfBoundedVNDF(float nv, float nh, float a) {
    float a2 = a * a;
    float tV = sqrt(nv * nv * (1.0 - a2) + a2);
    float k = boundedVNDF_k(nv, a);
    return lumGgxD(nh, a) / max(2.0 * (k * nv + tV), 1e-7);
}

void lumBuildBasis(vec3 n, out vec3 t, out vec3 bt) {
    float s = n.z >= 0.0 ? 1.0 : -1.0;
    float a = -1.0 / (s + n.z);
    float b = n.x * n.y * a;
    t = vec3(1.0 + s * n.x * n.x * a, s * b, -s * n.x);
    bt = vec3(b, s + n.y * n.y * a, -n.y);
}

// Strictly unbiased bounded VNDF (Dupuy & Benyoub 2023, no Cauchy tail cap).
vec3 lumSampleUnbiasedBoundedVNDF(vec3 V, vec3 N, float a, vec2 u) {
    vec3 t, bt;
    lumBuildBasis(N, t, bt);
    vec3 Ve = vec3(dot(V, t), dot(V, bt), max(dot(V, N), 1e-4));
    vec3 Vh = normalize(vec3(a * Ve.x, a * Ve.y, Ve.z));
    float k = boundedVNDF_k(Ve.z, a);
    float b = k * Vh.z;
    float phi = TWO_PI * u.y;
    float z = (1.0 - u.x) * (1.0 + b) - b;
    float sinT = sqrt(saturate(1.0 - z * z));
    vec3 Nh = vec3(sinT * cos(phi), sinT * sin(phi), z) + Vh;
    vec3 Ne = normalize(vec3(a * Nh.x, a * Nh.y, max(Nh.z, 0.0)));
    vec3 H = normalize(t * Ne.x + bt * Ne.y + N * Ne.z);
    return reflect(-V, H);
}

#endif
