#ifndef LIB_TERRAIN_FOG_GLSL
#define LIB_TERRAIN_FOG_GLSL
#include "/lib/TerrainGrid.glsl"

#ifdef TERRAIN_FOG
#include "/lib/Clouds.glsl"
#include "/lib/RasterLighting.glsl"

float valleyExtinction(vec3 pos) {
    vec2 grid = fogGridPosition(pos.xz) - 0.5;
    ivec2 i = ivec2(floor(grid));
    if (any(lessThan(i, ivec2(0))) || any(greaterThanEqual(i, ivec2(fogGridSide - 1)))) return 0.0;
    vec2 f = fract(grid);
    int k = fogCellIndex(i);
    vec4 field = mix(mix(readFogLayer(k), readFogLayer(k + 1), f.x),
                     mix(readFogLayer(k + fogGridSide), readFogLayer(k + fogGridSide + 1), f.x), f.y);
    if (field.z <= 0.0 || field.w < 0.01) return 0.0;
    float h = pos.y - field.x / field.w;
    float top = max(field.y / field.w, 0.01);
    return field.z * smoothstep(-2.0, 0.5, h) * (1.0 - smoothstep(0.18, 1.0, h / top));
}

float valleySunVisibility(vec3 pos, vec3 lightDir) {
    vec3 sp = (shadowProjection * (shadowModelView * vec4(pos, 1.0))).xyz;
    sp = vec3(distortShadowXY(sp.xy), sp.z * 0.5) * 0.5 + 0.5;
    float vis = 1.0;
    if (all(greaterThan(sp, vec3(0.0))) && all(lessThan(sp, vec3(1.0))))
        vis = step(sp.z - 0.00006, textureLod(shadowtex1, sp.xy, 0.0).r);
    #if defined(VOLUMETRIC_CLOUDS) && defined(CLOUD_SHADOWS)
        vis *= evalCloudShadow(pos, lightDir);
    #endif
    return vis;
}

vec2 terrainFogSpan(vec3 dir, float distanceToSurface) {
    if (isEyeInWater != 0 || FOG_TOP <= FOG_BOTTOM) return vec2(0.0);
    vec2 span = vec2(0.0, min(distanceToSurface, fogRange));
    vec2 bounds = vec2(FOG_BOTTOM, FOG_TOP) - gbufferModelViewInverse[3].y;
    if (abs(dir.y) > 1e-5) {
        bounds /= dir.y;
        span = vec2(max(span.x, min(bounds.x, bounds.y)), min(span.y, max(bounds.x, bounds.y)));
    } else if (bounds.x > 0.0 || bounds.y < 0.0) return vec2(0.0);
    return span;
}

struct FogLighting {
    vec3 direction;
    vec3 direct;
    vec3 ambient;
};

FogLighting terrainFogLighting(vec3 ray) {
    vec3 dir = getShadowLightDir();
    vec3 direct = getDirectLightColor() * (1.0 - smoothstep(0.45, 1.0, rainStrength)) * atmoHGPhase(dot(ray, dir), 0.48);
    return FogLighting(dir, direct, texelFetch(handSkyIrradianceTex, ivec2(2,1), 0).rgb);
}

// RGB is integrated in-scattering; alpha is surviving radiance.
void integrateTerrainFogStep(inout vec4 fog, vec3 dir, float t, float dt, FogLighting light) {
    vec3 pos = gbufferModelViewInverse[3].xyz + t * dir;
    float sigma = valleyExtinction(pos) * (1.0 - smoothstep(188.0, fogRange, t));
    if (sigma <= 0.0) return;
    float trans = exp(-sigma * dt);
    vec3 source = light.ambient;
    if (maxOf(light.direct) > 1e-5) source += light.direct * valleySunVisibility(pos, light.direction);
    fog.rgb += fog.a * (1.0 - trans) * 0.94 * source;
    fog.a *= trans;
}

vec4 traceTerrainFog(vec3 dir, float distanceToSurface, float jitter, int steps) {
    vec4 fog = vec4(0.0, 0.0, 0.0, 1.0);
    vec2 span = terrainFogSpan(dir, distanceToSurface);
    if (span.y <= span.x) return fog;
    float dt = (span.y - span.x) / float(steps);
    FogLighting light = terrainFogLighting(dir);
    for (int j = 0; j < steps; ++j)
        integrateTerrainFogStep(fog, dir, span.x + (float(j) + jitter) * dt, dt, light);
    return fog;
}
#endif
#endif
