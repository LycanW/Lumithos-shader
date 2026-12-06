#ifndef LIB_WATER_FOG_GLSL
#define LIB_WATER_FOG_GLSL
#include "/lib/TerrainFog.glsl"

#if defined(DISTANT_HORIZONS) && defined(TERRAIN_FOG) && DEBUG_VIEW == 0
// Both water meshes sample the same camera-to-surface fog. The 4x4 scratch
// tiles hold in-scattering and transmission at 16 depths, after the opaque fog guide rows.
const int waterFogSlices = 16;
const int waterFogSpacing = 8;
const vec4 clearWaterAir = vec4(0.0, 0.0, 0.0, 1.0);

ivec2 waterFogTile(int slice, ivec2 grid, ivec2 res) {
    return ivec2(slice & 3, slice >> 2) * grid + ivec2(0, (res.y + 3) / 4);
}

#ifdef WRITE_WATER_FOG
void storeWaterFog(ivec2 cell, ivec2 res) {
    ivec2 grid = res / waterFogSpacing;
    if (any(greaterThanEqual(cell, grid)) || isEyeInWater != 0 || FOG_TOP <= FOG_BOTTOM) return;
    vec2 uv = (vec2(cell) + 0.5) / vec2(grid);
    vec3 ray = normalize(mat3(gbufferModelViewInverse) * screenToView(vec3(uv, 0.5)));
    vec2 span = terrainFogSpan(ray, fogRange);
    FogLighting light = terrainFogLighting(ray);
    vec4 fog = clearWaterAir;
    float start = span.x;
    for (int i = 0; i < waterFogSlices; ++i) {
        float u = float(i + 1) / float(waterFogSlices);
        float end = mix(span.x, span.y, u * u);
        float dt = (end - start) * 0.5;
        if (dt > 0.0) {
            integrateTerrainFogStep(fog, ray, start + 0.5 * dt, dt, light);
            integrateTerrainFogStep(fog, ray, start + 1.5 * dt, dt, light);
        }
        imageStore(scratchImg, waterFogTile(i, grid, res) + cell, fog);
        start = end;
    }
}
#else
uniform sampler2D scratchTex;

vec4 waterFogSlice(int slice, vec2 cell, ivec2 grid, ivec2 res) {
    ivec2 tile = waterFogTile(slice, grid, res);
    ivec2 a = ivec2(cell);
    ivec2 b = min(a + 1, grid - 1);
    vec2 f = fract(cell);
    return mix(mix(texelFetch(scratchTex, tile + a, 0), texelFetch(scratchTex, tile + ivec2(b.x, a.y), 0), f.x),
               mix(texelFetch(scratchTex, tile + ivec2(a.x, b.y), 0), texelFetch(scratchTex, tile + b, 0), f.x), f.y);
}
#endif
#endif

#if defined(TERRAIN_FOG) && DEBUG_VIEW == 0 && !defined(WRITE_WATER_FOG)
vec4 translucentTerrainFog(bool water, vec3 dir, vec3 view, float dist) {
    #ifdef DISTANT_HORIZONS
    if (water) {
        vec2 span = terrainFogSpan(dir, fogRange);
        if (span.y <= span.x || dist <= span.x) return clearWaterAir;
        ivec2 res = renderRes();
        ivec2 grid = res / waterFogSpacing;
        // Project the actual surface ray: DH can use a different projection.
        vec2 uv = viewToScreen(view).xy;
        if (all(greaterThan(grid, ivec2(0))) && all(greaterThanEqual(uv, vec2(0.0))) && all(lessThanEqual(uv, vec2(1.0)))) {
            vec2 cell = clamp(uv * vec2(grid) - 0.5, vec2(0.0), vec2(grid - 1));
            if (dist >= span.y) return waterFogSlice(waterFogSlices - 1, cell, grid, res);
            // Checkpoints are spaced quadratically. Interpolate by distance within the interval.
            float d = (dist - span.x) / (span.y - span.x) * float(waterFogSlices * waterFogSlices);
            int i = min(int(sqrt(d)), waterFogSlices - 1);
            vec4 before = i == 0 ? clearWaterAir : waterFogSlice(i - 1, cell, grid, res);
            float fraction = (d - float(i * i)) / float(2 * i + 1);
            return mix(before, waterFogSlice(i, cell, grid, res), fraction);
        }
    }
    #endif
    return traceTerrainFog(dir, dist, 0.5, 16);
}
#endif
#endif
