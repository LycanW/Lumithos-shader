#ifndef LUMI_TRANSMISSION_GLSL
#define LUMI_TRANSMISSION_GLSL

#include "/lib/core/Math.glsl"

#include "/lib/core/Color.glsl"

// Spectral extinction per block, shared by camera, shadow and voxel rays.
vec3 waterExtinction(vec3 biomeSrgb) {
    vec3 biomeLin = srgbToLinear(clamp(biomeSrgb, vec3(0.04), vec3(1.0)));
    vec3 biomeChroma = biomeLin / max(maxOf(biomeLin), 1e-3);
    return vec3(0.130, 0.054, 0.042) - 0.014 * log(max(biomeChroma, vec3(0.12)));
}

// ---- Stained-Glass / Translucent Light Tinting & Colored Emitters ----
// Physical translucent filter transmittance: keeps white glass clear, black/tinted glass dark,
// and delivers rich chromatic tinting for single- or multi-layer stained glass.
vec3 evalGlassTransmittance(vec3 srgbCol, float alpha) {
    vec3 lin = srgbToLinear(saturate(srgbCol));
    float maxC = maxOf(lin);
    vec3 chroma = (maxC > 1e-4) ? (lin / maxC) : vec3(0.0);
    vec3 deepTint = pow(saturate(chroma), vec3(1.35)) * mix(0.05, 0.96, pow(saturate(maxC), 0.42));
    float tintStrength = saturate(alpha * 2.2);
    return mix(vec3(1.0), deepTint, tintStrength);
}

#endif
