#ifndef LIB_SURFACE_LIGHTING_GLSL
#define LIB_SURFACE_LIGHTING_GLSL

#include "/lib/surface/GGX.glsl"
#include "/lib/surface/LabPBR.glsl"

#include "/lib/trace/VoxelTraceHit.glsl"

// Response of a traced surface to incident direct and cached light.
// Emission, visibility and accumulated path throughput belong to the caller.
vec3 secondaryHitLighting(TraceHit hit, vec3 rayDir, vec3 lightDir, vec3 direct, vec3 bounce, bool mirrorPath) {
    if (!isLabPBRMetal(hit.f0)) return hit.albedo * (direct * INV_PI + bounce);
    float nv = max(-dot(hit.normal, rayDir), 1e-4);
    vec3 F0 = evalLabPBRF0(hit.f0, hit.albedo);
    vec3 reflected = evalEnvBRDF(F0, nv, hit.roughness) * bounce;
    if (maxOf(direct) > 0.0) {
        float nl = max(dot(hit.normal, lightDir), 0.0);
        vec3 response;
        if (mirrorPath) {
            #ifdef LUMITHOS_OVERWORLD
                vec3 h = normalize(lightDir - rayDir);
                vec3 F = fresnelSchlick(F0, saturate(dot(-rayDir, h)));
                response = F * directGGXLobe(nv, nl, saturate(dot(hit.normal, h)), hit.roughness);
            #else
                response = vec3(0.0);
            #endif
        } else {
            response = evalEnvBRDF(F0, nl, hit.roughness) * INV_PI;
        }
        reflected += direct * response;
    }
    return reflected;
}

#endif
