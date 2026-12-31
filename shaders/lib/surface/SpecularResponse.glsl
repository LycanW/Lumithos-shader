#ifndef LUMI_SPECULAR_RESPONSE_GLSL
#define LUMI_SPECULAR_RESPONSE_GLSL

#include "/lib/surface/LabPBR.glsl"

bool usesMirrorDirection(float roughness) {
    return roughness < 0.08;
}

// Conductors need a specular response even when only the local environment is available.
float specularTraceWeight(float roughness, bool metal) {
    return metal ? 1.0 : 1.0 - smoothstep(0.50, SPECULAR_ROUGH_CUTOFF, roughness);
}

bool hasSpecularTrace(float roughness, float f0Raw, bool isHand) {
    #ifdef SPECULAR_REFLECTIONS
        return !isHand && (roughness <= SPECULAR_ROUGH_CUTOFF || isLabPBRMetal(f0Raw));
    #else
        return false;
    #endif
}

#endif
