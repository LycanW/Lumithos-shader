#ifndef LIB_MIRROR_SKY_GLSL
#define LIB_MIRROR_SKY_GLSL

#include "/lib/history/GuideLayout.glsl"
#include "/lib/frame/Projection.glsl"

#include "/lib/core/Bilinear.glsl"
#include "/lib/environment/Atmosphere.glsl"
#if defined(LUMI_VISIBLE_SKY) && defined(STAGE_OPAQUE_SPECULAR)
    #error Opaque reflection precedes the current sky publication
#endif
#ifdef LUMI_VISIBLE_SKY
    #include "/lib/history/SurfaceGuide.glsl"
    #include "/lib/trace/ScreenReflectionTrace.glsl"
#endif
#if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
#include "/lib/environment/ScreenCloudTiles.glsl"
#endif

// Unified sky + volumetric cloud lookup with a single evalSkyAtmosphere call site:
// when useMirrorCache is true, samples the 1536x512 paged angular cloud cache when
// resident, falling back seamlessly to the 128x64 cloud dome elsewhere.
vec3 evalMirrorSkyEx(vec3 dir, bool useMirrorCache, bool includeDisc) {
    vec3 d = normalize(dir);
    vec3 airlight;
    vec3 sky = evalSkyAtmosphere(d, includeDisc, airlight);
    #if defined(VOLUMETRIC_CLOUDS) && !defined(STAGE_CLOUD_SKY_WRITE) && !defined(STAGE_CLOUD_NOISE_WRITE)
        vec2 uv;
        if (cloudDomeUV(d, uv)) {
            vec4 cloud;
            #if CLOUD_MODE == 1 && DEBUG_VIEW == 0
                if (useMirrorCache) cloud = cloudAtlasResolve(uv, d, airlight);
                else
            #endif
                cloud = sampleCloudDome(uv);
            sky = compositeCloudDome(sky, cloud);
        }
    #endif
    return sky;
}

// Current-frame sky and the off-screen dome represent the same distant source.
// Apply visibility once to both, before blending with any actual geometry hit.
vec3 lookupReflectionSky(vec3 dir, bool useMirrorCache, bool reuseScreen) {
    #ifdef LUMITHOS_END
        const bool includeDisc = true;
    #else
        bool includeDisc = useMirrorCache;
    #endif
    vec3 screenSky = vec3(0.0);
    float coverage = 0.0;
    // D2 runs before the sky render. Its rays can only see the sky model.
    #if defined(SPECULAR_REFLECTIONS) && defined(SPECULAR_SSR) && defined(LUMI_VISIBLE_SKY)
        if (reuseScreen && useMirrorCache) {
            // Sky is at infinity. Project its direction, not the last march
            // sample. Reuse the current sky/cloud render only on unobstructed taps.
            vec4 clip = gbufferProjection * vec4(mat3(gbufferModelView) * dir, 0.0);
            if (clip.w > 1e-5) {
                vec2 uv = 0.5 + 0.5 * (clip.xy / clip.w + currentTaaJitterNdc());
                vec2 res = screenSize();
                vec2 pos = uv * res - 0.5;
                ivec2 p = ivec2(floor(pos));
                if (all(greaterThanEqual(p, ivec2(0))) && all(lessThan(p + 1, ivec2(res)))) {
                    vec2 edge = min(pos, res - 1.0 - pos);
                    float edgeFade = smoothstep(0.0, 4.0, minOf(edge));
                    vec2 f = fract(pos);
                    for (int i = 0; i < 4; ++i) {
                        ivec2 corner = bilinearCorner(i);
                        ivec2 q = p + corner;
                        if (!historyShowsSky(texelFetch(prevGuideTex, q + prevGuideOffset(frameCounter), 0))) continue;
                        vec2 axis = bilinearAxisWeights(f, corner);
                        // Keep the original rounding at the coverage threshold below.
                        float weight = edgeFade * axis.x * axis.y;
                        screenSky += weight * texelFetch(colortex5, q, 0).rgb;
                        coverage += weight;
                    }
                    if (coverage >= 0.99999) return screenSky;
                }
            }
        }
    #endif
    return screenSky + (1.0 - coverage) * evalMirrorSkyEx(dir, useMirrorCache, includeDisc);
}

vec3 sampleReflectionSky(vec3 dir, bool mirror, bool reuseScreen, float visibility) {
    if (visibility <= 0.0) return vec3(0.0);
    return visibility * lookupReflectionSky(dir, mirror, reuseScreen);
}

vec3 reflectionSky(vec3 dir, bool mirror, float skyLight) {
    return sampleReflectionSky(dir, mirror, true, reflectionSkyVisibility(skyLight));
}

#ifdef LUMI_VISIBLE_SKY
// Screen and voxel hits already carry real radiance, even when it is black.
// Only the part of a miss without a visible sky can fall back to the water.
vec3 translucentReflectionSky(vec3 dir, bool mirror, float visibility, vec3 skyThroughput,
                              float screenWeight, out vec3 unresolved) {
    unresolved = (1.0 - screenWeight) * (1.0 - visibility) * skyThroughput;
    return skyThroughput * sampleReflectionSky(dir, mirror, true, visibility);
}
#endif

// Preserve the lightmap falloff of the low-cost ambient approximation.
float ambientReflectionWeight(float skyLight) {
    return (0.15 + 0.85 * skyLight) * reflectionSkyVisibility(skyLight);
}

vec3 ambientReflectionSky(vec3 normal, float skyLight) {
    float weight = ambientReflectionWeight(skyLight);
    if (weight <= 0.0) return vec3(0.0);
    return weight * diffuseSky(normal);
}

#endif
