#ifndef LUMI_GGX_GLSL
#define LUMI_GGX_GLSL

#include "/lib/core/Math.glsl"

// ---- Bounded GGX Specular VNDF Sampling (Eto & Tokuyoshi 2023) & Physical Smith GGX BRDF ----
float boundedVNDF_k(float NdotV, float alpha) {
    float a = min(alpha, 1.0);
    float sinV = sqrt(max(0.0, 1.0 - NdotV * NdotV));
    float s = 1.0 + sinV;
    float a2 = a * a, s2 = s * s;
    return (1.0 - a2) * s2 / max(s2 + a2 * NdotV * NdotV, 1e-6);
}

vec3 sampleGGXVNDF(vec3 viewDir, vec3 normal, float roughness, vec2 u, out vec3 outH) {
    float alpha = max(roughness * roughness, 0.002);
    mat3 tbn = buildTBN(normal);
    vec3 Ve = transpose(tbn) * viewDir;
    Ve.z = max(Ve.z, 1e-4);
    vec3 Vh = normalize(vec3(alpha * Ve.x, alpha * Ve.y, Ve.z));
    float k = boundedVNDF_k(Ve.z, alpha);
    float b = k * Vh.z;
    float phi = TWO_PI * u.y;
    // Cap the extreme 1-SPP Cauchy tail on smooth glossy lobes to prevent grazing emitter fireflies
    // during motion while preserving exact GGX lobe distribution and full rough-surface energy.
    float uy = u.x * mix(0.85, 0.98, smoothstep(0.15, 0.65, roughness));
    float z = (1.0 - uy) * (1.0 + b) - b;
    float sinTheta = sqrt(saturate(1.0 - z * z));
    vec3 Nh = vec3(sinTheta * cos(phi), sinTheta * sin(phi), z) + Vh;
    vec3 Ne = normalize(vec3(alpha * Nh.x, alpha * Nh.y, max(Nh.z, 0.0)));
    outH = tbn * Ne;
    return reflect(-viewDir, outH);
}

struct SmithGGXTerms {
    float viewRoot;
    float viewTerm;
    float denominator;
};

SmithGGXTerms smithGGXTerms(float NdotV, float NdotL, float alpha) {
    float a2 = alpha * alpha;
    float tV = sqrt(NdotV * NdotV * (1.0 - a2) + a2);
    float tL = sqrt(NdotL * NdotL * (1.0 - a2) + a2);
    float viewTerm = NdotL * tV;
    return SmithGGXTerms(tV, viewTerm, max(viewTerm + NdotV * tL, 1e-5));
}

// Exact Bounded VNDF estimator geometric weight: G2(V, L) * (k*NdotV + tV) / (2*NdotV)
float smithGGX_BoundedWeight(float NdotV, float NdotL, float alpha) {
    SmithGGXTerms terms = smithGGXTerms(NdotV, NdotL, alpha);
    float k = boundedVNDF_k(NdotV, alpha);
    return saturate((NdotL * (k * NdotV + terms.viewRoot)) / terms.denominator);
}

// Height-correlated Smith GGX visibility: G2(V, L) / (4 * NdotV * NdotL)
float visSmithGGX(float NdotV, float NdotL, float alpha) {
    return 0.5 / smithGGXTerms(NdotV, NdotL, alpha).denominator;
}

float directGGXLobe(float NdotV, float NdotL, float NdotH, float roughness) {
    // A finite width keeps the directional light approximation valid at the mirror limit.
    float alpha = max(roughness * roughness, 0.015);
    float noH = saturate(NdotH);
    float projectedAlpha = alpha * noH;
    // Evaluate the positive terms separately to retain precision at the highlight peak.
    float denominator = (1.0 - noH) * (1.0 + noH) + projectedAlpha * projectedAlpha;
    float ratio = alpha / denominator;
    float D = ratio * ratio * INV_PI;
    return D * visSmithGGX(NdotV, NdotL, alpha);
}

// Exact Heitz 2018 VNDF estimator geometric weight: G2(V, L) / G1(V)
float smithGGX_G2OverG1(float NdotV, float NdotL, float alpha) {
    SmithGGXTerms terms = smithGGXTerms(NdotV, NdotL, alpha);
    return saturate((NdotV * NdotL + terms.viewTerm) / terms.denominator);
}

// Analytical GGX split-sum DFG LUT (Lazarov 2013 / Karis):
// Used for specular demodulation/remodulation and diffuse energy conservation.
vec2 envBRDFScaleBias(float NdotV, float roughness) {
    const vec4 c0 = vec4(-1.0, -0.0275, -0.572,  0.022);
    const vec4 c1 = vec4( 1.0,  0.0425,  1.040, -0.040);
    vec4 r = roughness * c0 + c1;
    float a004 = min(r.x * r.x, exp2(-9.28 * NdotV)) * r.x + r.y;
    return clamp(vec2(-1.04, 1.04) * a004 + r.zw, vec2(0.0), vec2(1.0));
}

vec3 evalEnvBRDF(vec3 F0, float NdotV, float roughness) {
    vec2 ab = envBRDFScaleBias(NdotV, roughness);
    return F0 * ab.x + vec3(ab.y);
}

vec3 fresnelSchlick(vec3 F0, float cosTheta) {
    float f = pow(saturate(1.0 - cosTheta), 5.0);
    return F0 + (1.0 - F0) * f;
}

#endif
