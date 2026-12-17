#ifndef LIB_SCREEN_HISTORY_GLSL
#define LIB_SCREEN_HISTORY_GLSL

#include "/lib/EmitterGeometry.glsl"
#define LUMI_SSR_SAMPLE_DEPTH
#include "/fx/lib/ScreenReflectionTrace.glsl"
#undef LUMI_SSR_SAMPLE_DEPTH

// Both opaque paths read the previously shaded surface. Only the caller knows
// whether direct lighting or another directional bounce needs a voxel hit.
bool traceScreenHistory(vec3 viewPos, vec3 geoNormal, vec3 rayDir, int steps, float dither,
                        out ScreenReflectionHit hit, out vec4 lighting) {
    vec3 origin = viewPos + (mat3(gbufferModelView) * geoNormal) * 0.04;
    hit = traceScreenDepth(origin, rayDir, steps, dither, 0.25);
    if (hit.previousUv.x < 0.0) return false;

    vec2 res = screenSize();
    ivec2 pixel = clamp(ivec2(hit.previousUv * res), ivec2(0), ivec2(res) - 1);
    lighting = texelFetch(colortex5, pixel, 0);
    // History combines reflected and emitted light. A distant emitter needs
    // a voxel hit so its contribution can be range-tested separately.
    return (!beyondEmitterRange(hit.distance) || lighting.a <= 0.0)
        && !any(isnan(lighting.rgb)) && !any(isinf(lighting.rgb));
}

#endif
