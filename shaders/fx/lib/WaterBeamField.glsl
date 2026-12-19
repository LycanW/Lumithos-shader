#ifndef LIB_WATER_BEAM_FIELD_GLSL
#define LIB_WATER_BEAM_FIELD_GLSL
#include "/fx/lib/TerrainGrid.glsl"

#if defined(WATER_CAUSTICS) && defined(LUMITHOS_OVERWORLD)
// Append to binding 8 after the largest LOD + fog height and bounds layout.
// Keeping the offsets fixed also works in dimensions with neither feature.
const int waterHeightWord = 155664 / 4;
const int waterFluxWord = waterHeightWord + 64 * 64;
const int waterFluxLayers = 9;
#define WATER_HEIGHT(cell) TERRAIN_WORD(waterHeightWord + (cell).x + 64 * (cell).y)
#define WATER_FLUX(cell, layer) TERRAIN_WORD(waterFluxWord + (cell).x + 160 * ((cell).y + 160 * (layer)))
const float waterBeamScale = 3.0; // irradiance texels per block
const float waterFluxUnit = 4096.0;
const float noWaterHeight = -1000000.0;

ivec2 waterHeightCell(vec2 relativeXZ) {
    return ivec2(floor(relativeXZ + cameraPositionFract.xz)) + 32;
}

float waterColumnHeight(ivec2 cell) {
    if (any(lessThan(cell, ivec2(0))) || any(greaterThanEqual(cell, ivec2(64)))) return noWaterHeight;
    int value = WATER_HEIGHT(cell);
    return value == 0 ? noWaterHeight : float(value - 1048576) / 64.0 - cameraPositionFract.y;
}

#ifndef WRITE_WATER_BEAMS
float waterInterfaceWeight(ivec2 cell, float top) {
    return 1.0 - smoothstep(0.45, 1.5, abs(waterColumnHeight(cell) - top));
}

float waterFluxSlice(ivec2 cell, vec2 f, int layer) {
    int a = WATER_FLUX(cell, layer);
    int b = WATER_FLUX(cell + ivec2(1, 0), layer);
    int c = WATER_FLUX(cell + ivec2(0, 1), layer);
    int d = WATER_FLUX(cell + 1, layer);
    return mix(mix(float(a), float(b), f.x), mix(float(c), float(d), f.x), f.y) / waterFluxUnit;
}

// Coordinates follow the mean refracted ray. Only the deviation caused by
// waves shifts between slices, so oblique shafts do not break up into plates.
float waterBeamGain(vec3 pos, vec3 toLightInWater, float depth, out float coverage) {
    vec2 entry = pos.xz + toLightInWater.xz * (depth / toLightInWater.y);
    vec2 q = (entry + cameraPositionFract.xz) * waterBeamScale + 79.5;
    float edge = min(min(q.x, q.y), min(159.0 - q.x, 159.0 - q.y));
    coverage = smoothstep(1.0, 13.0, edge) * (1.0 - smoothstep(18.0, 24.0, depth));
    if (coverage <= 0.0) return 1.0;
    // Other pools can overlie the current one. Only use the field for the
    // interface through which this light path entered the water.
    vec2 column = entry + cameraPositionFract.xz + 31.5;
    ivec2 c = ivec2(floor(column));
    vec2 w = fract(column);
    float top = pos.y + depth;
    coverage *= mix(mix(waterInterfaceWeight(c, top), waterInterfaceWeight(c + ivec2(1, 0), top), w.x),
                    mix(waterInterfaceWeight(c + ivec2(0, 1), top), waterInterfaceWeight(c + 1, top), w.x), w.y);
    if (coverage <= 0.0) return 1.0;
    float layer = sqrt(max(depth, 0.0) / 0.375);
    int lo = min(int(layer), waterFluxLayers - 2);
    ivec2 cell = ivec2(floor(q));
    vec2 f = fract(q);
    return mix(waterFluxSlice(cell, f, lo), waterFluxSlice(cell, f, lo + 1), layer - float(lo));
}
#endif
#endif
#endif
