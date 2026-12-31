#ifndef LUMI_CELESTIAL_GLSL
#define LUMI_CELESTIAL_GLSL

// ---- Sun / Sky Directions ----
#ifdef LUMITHOS_END
uniform vec3 endFlashPosition;
uniform float endFlashIntensity;
#endif

vec3 getShadowLightDir() {
    #ifdef LUMITHOS_END
        vec3 flash = mat3(gbufferModelViewInverse) * endFlashPosition;
        return dot(flash, flash) > 0.01 ? normalize(flash) : vec3(0.0, 1.0, 0.0);
    #elif defined(LUMITHOS_NETHER)
        // No celestial directional light, but callers still need a finite
        // direction. Do not disable shadow: it also voxelizes the scene.
        return vec3(0.0, 1.0, 0.0);
    #else
    return normalize(mat3(gbufferModelViewInverse) * shadowLightPosition);
    #endif
}

vec3 getSunDir() {
    return normalize(mat3(gbufferModelViewInverse) * sunPosition);
}

bool isNight() {
    return sunAngle > 0.5;
}

#endif
