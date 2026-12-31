#ifndef LUMI_DISTRIBUTIONS_GLSL
#define LUMI_DISTRIBUTIONS_GLSL

#include "/lib/core/Math.glsl"

// ---- Sampling Helpers ----
vec3 sampleCosineHemisphere(vec3 n, vec2 u) {
    float phi = TWO_PI * u.x;
    float cosTheta = sqrt(max(1.0 - u.y, 0.0));
    float sinTheta = sqrt(max(u.y, 0.0));
    return buildTBN(n) * vec3(sinTheta * cos(phi), sinTheta * sin(phi), cosTheta);
}

vec3 sampleVMF(vec3 mu, float kappa, vec2 u) {
    float eps = max(u.x, 1e-6);
    float cosTheta = clamp(1.0 + log(eps + (1.0 - eps) * exp(-2.0 * kappa)) / kappa, -1.0, 1.0);
    float sinTheta = sqrt(max(0.0, 1.0 - cosTheta * cosTheta));
    float phi = TWO_PI * u.y;
    return buildTBN(mu) * vec3(sinTheta * cos(phi), sinTheta * sin(phi), cosTheta);
}

float pdfVMF(vec3 w, vec3 mu, float kappa) {
    if (kappa < 1e-3) return 1.0 / (4.0 * PI);
    float denom = TWO_PI * (1.0 - exp(-2.0 * kappa));
    return (kappa / max(denom, 1e-6)) * exp(kappa * (dot(w, mu) - 1.0));
}

#endif
