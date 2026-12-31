#ifndef LUMI_LAB_PBR_GLSL
#define LUMI_LAB_PBR_GLSL

// ---- Full LabPBR 1.3 Specular Decode ----
// R: perceptual smoothness -> perceptualRoughness = 1 - R (GGX squares once: alpha = r^2)
// G: raw F0 byte (0..229 dielectric, 230..237 hardcoded metals, 238..255 albedo-tinted metal)
// B: 0..64 porosity [0..1], 65..255 subsurface scattering [0..1]
// A: 1..254 emission [0..1], 0 & 255 = none
float decodeLabPBREmission(float a) {
    return (a > (0.5 / 255.0) && a < (254.5 / 255.0)) ? a : 0.0;
}

void decodeLabPBR(vec4 specTex, out float perceptualRoughness, out float f0Raw, out float porosity, out float sss, out float emission) {
    perceptualRoughness = saturate(1.0 - specTex.r);
    f0Raw = saturate(specTex.g);
    int bCode = int(round(saturate(specTex.b) * 255.0));
    if (bCode <= 64) {
        porosity = float(bCode) * (1.0 / 64.0);
        sss = 0.0;
    } else {
        porosity = 0.0;
        sss = float(bCode - 65) * (1.0 / 190.0);
    }
    emission = decodeLabPBREmission(specTex.a);
}

bool isLabPBRMetal(float f0Raw) {
    return f0Raw >= (229.5 / 255.0);
}

// Explicit texel emission takes precedence, including on metals. Only the block-light fallback is masked.
float surfaceEmission(float pbrEmit, float blockEmit, float f0Raw, vec3 albedoLinear) {
    if (pbrEmit > 0.0 || blockEmit <= 0.0 || isLabPBRMetal(f0Raw)) return pbrEmit;
    return blockEmit * pow(saturate((maxOf(albedoLinear) - 0.15) * (1.0 / 0.85)), 1.5);
}

vec3 evalLabPBRF0(float f0Raw, vec3 albedoLinear) {
    int code = int(round(saturate(f0Raw) * 255.0));
    if (code < 230) {
        return vec3(max(f0Raw, 0.02));
    }
    if (code >= 238) {
        return albedoLinear;                               // 238..255: Albedo-tinted metal
    }
    vec3 metalF0;
    if (code == 230)      metalF0 = vec3(0.562, 0.565, 0.578); // Iron
    else if (code == 231) metalF0 = vec3(1.000, 0.766, 0.336); // Gold
    else if (code == 232) metalF0 = vec3(0.913, 0.921, 0.925); // Aluminum
    else if (code == 233) metalF0 = vec3(0.550, 0.556, 0.554); // Chrome
    else if (code == 234) metalF0 = vec3(0.955, 0.637, 0.538); // Copper
    else if (code == 235) metalF0 = vec3(0.632, 0.626, 0.641); // Lead
    else if (code == 236) metalF0 = vec3(0.672, 0.637, 0.585); // Platinum
    else                  metalF0 = vec3(0.972, 0.960, 0.915); // Silver
    // Preserve artist-painted panel seams, rivets, hinges, and crevices in albedo on hardcoded
    // LabPBR metals (230..237) while keeping polished metal faces at 100% physical F0!
    float detail = clamp(maxOf(albedoLinear) * 1.25, 0.04, 1.0);
    return metalF0 * detail;
}

#endif
