#ifndef LIB_MIRROR_SKY_GLSL
#define LIB_MIRROR_SKY_GLSL

#include "/fx/lib/Atmosphere.glsl"
#include "/fx/lib/ScreenReflectionTrace.glsl"
#if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
#include "/fx/lib/ScreenCloudTiles.glsl"
#endif

// Unified sky + volumetric cloud lookup with a single evalSkyAtmosphere call site:
// when useMirrorCache is true, samples the 1536x512 paged angular cloud cache when
// resident, falling back seamlessly to the 128x64 cloud dome elsewhere.
vec3 evalMirrorSkyEx(vec3 dir, bool useMirrorCache, bool includeDisc) {
    vec3 d = normalize(dir);
    vec3 sky = evalSkyAtmosphere(d, includeDisc);
    #if defined(VOLUMETRIC_CLOUDS) && !defined(STAGE_CLOUD_SKY_WRITE) && !defined(STAGE_CLOUD_NOISE_WRITE)
        bool fullSphere = cloudDomeIncludesLowerHemisphere();
        if (fullSphere || d.y > -0.02) {
            vec2 uv = cloudDomeDirToUV(d, fullSphere);
            vec4 cl;
            #if CLOUD_MODE == 1 && DEBUG_VIEW == 0
                if (useMirrorCache) cl = cloudAtlasResolve(uv, d);
                else
            #endif
            {
                const vec2 cRes = vec2(CLOUD_SKY_RES);
                vec2 cuv = (clamp(uv, vec2(0.0), vec2(1.0)) * (cRes - 1.0) + 0.5) / cRes;
                cl = textureLod(colortex10, cuv, 0.0);
            }
            sky = max(sky * saturate(cl.a) + max(cl.rgb, vec3(0.0)), vec3(0.0));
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
    #if defined(SPECULAR_REFLECTIONS) && defined(SPECULAR_SSR)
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
                    float edgeFade = smoothstep(0.0, 4.0, min(edge.x, edge.y));
                    vec2 f = fract(pos);
                    for (int i = 0; i < 4; ++i) {
                        ivec2 corner = ivec2(i & 1, i >> 1);
                        ivec2 q = p + corner;
                        if (texelFetch(prevGuideTex, q + prevGuideOffset(frameCounter), 0).w != 0.0) continue;
                        vec2 w = mix(1.0 - f, f, vec2(corner));
                        float weight = edgeFade * w.x * w.y;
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

// Preserve the lightmap falloff of the low-cost ambient approximation.
float ambientReflectionWeight(float skyLight) {
    return (0.15 + 0.85 * skyLight) * reflectionSkyVisibility(skyLight);
}

vec3 ambientReflectionSky(vec3 normal, float skyLight) {
    float weight = ambientReflectionWeight(skyLight);
    if (weight <= 0.0) return vec3(0.0);
    return weight * evalSky(normal, false);
}

#endif
