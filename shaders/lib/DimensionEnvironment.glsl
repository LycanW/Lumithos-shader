#ifndef LIB_DIMENSION_ENVIRONMENT_GLSL
#define LIB_DIMENSION_ENVIRONMENT_GLSL

// Alternate environments use scene-linear radiance and no screen derivatives:
// the same functions are called by primary shading, voxel rays and cache updates.
#ifdef LUMITHOS_NETHER
vec3 evalDimensionSky(vec3 direction, float angularFootprint, bool detailed) {
    float horizon = exp2(-3.0 * direction.y * direction.y);
    return mix(vec3(0.018, 0.004, 0.002), vec3(0.065, 0.014, 0.006), horizon);
}

void evalDimensionFog(vec3 worldPos, vec3 direction, out vec3 transmittance, out vec3 inscatter) {
    vec3 extinction = vec3(0.010, 0.016, 0.022);
    transmittance = exp(-extinction * max(length(worldPos) - 8.0, 0.0) * float(FOG_DENSITY));
    inscatter = evalDimensionSky(normalize(direction), 0.0, false) * (1.0 - transmittance);
}
#endif

#endif
