#include "/program/IrisBindings.glsl"
#include "/lib/scene/TerrainGrid.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
const ivec3 workGroups = ivec3(8, 8, 1);

#ifdef LUMI_FOG_TERRAIN_GRID
#define WRITE_FRAME_ATLAS
#include "/lib/frame/FrameAtlas.glsl"

int groundAt(ivec2 cell) {
    if (any(lessThan(cell, ivec2(0))) || any(greaterThanEqual(cell, ivec2(fogGridSide)))) return fogMissing;
    int y = FOG_HEIGHT(fogCellIndex(cell));
    return y != fogMissing && y < -fogLodBias / 2 ? y + fogLodBias : y;
}

float fogRandom(ivec2 cell, int mask) {
    uvec2 p = uvec2(cell & mask);
    uint h = p.x * 0x9e3779b9u ^ p.y * 0x85ebca6bu;
    return float(terrainHashMix(h)) * (1.0 / 4294967296.0);
}

float fogPatch(vec2 p, int mask) {
    ivec2 i = ivec2(floor(p));
    vec2 f = fract(p);
    f = smoothstep(0.0, 1.0, f);
    return mix(mix(fogRandom(i, mask), fogRandom(i + ivec2(1, 0), mask), f.x),
               mix(fogRandom(i + ivec2(0, 1), mask), fogRandom(i + 1, mask), f.x), f.y);
}
#endif

void main() {
    #ifdef LUMI_FOG_TERRAIN_GRID
    ivec2 cell = ivec2(gl_GlobalInvocationID.xy);
    ivec2 fogTexel = fogLayerOrigin + cell;
    int ground = groundAt(cell);
    if (ground == fogMissing) {
        imageStore(exposureImg, fogTexel, vec4(0.0));
        return;
    }
    // Opposing banks distinguish a depression from a single hillside or ridge.
    const ivec2 axes[4] = ivec2[4](ivec2(6, 0), ivec2(0, 6), ivec2(4, 4), ivec2(4, -4));
    float relief = 0.0;
    float downhill = 0.0;
    for (int i = 0; i < 4; ++i) {
        int left = groundAt(cell - axes[i]);
        int right = groundAt(cell + axes[i]);
        relief = max(relief, float(min(left, right) - ground) / 16.0);
        if (left != fogMissing) downhill = max(downhill, float(ground - left) / 16.0);
        if (right != fogMissing) downhill = max(downhill, float(ground - right) / 16.0);
    }
    vec2 grid = vec2(((cameraPositionInt.xz >> 3) + cell - 32) & 511) + 0.5;
    // Periodic spatial tiles also meet continuously at the frameTimeCounter wrap.
    float clock = frameTimeCounter / 3600.0;
    vec2 drift = vec2(512.0, 0.0) * clock;
    float patches = 0.72 * fogPatch((grid - drift) / 8.0, 63)
                  + 0.28 * fogPatch((grid.yx - drift.yx) / 4.0, 127);
    float basin = smoothstep(1.0, 16.0, relief);
    float moist = max(rainStrength, wetness);

    // Diurnal radiation-fog cycle: densest and deepest from pre-dawn through early morning,
    // burning off under midday sun, lightly returning at dusk; rain/wetness keeps valleys misty all day.
    vec2 diurnal = fogDiurnalFactors();
    float clearDiurnal = min(0.18 + 0.92 * diurnal.x + 0.22 * diurnal.y, 1.15);
    float diurnalScale = mix(clearDiurnal, 1.0, moist);

    float patchCover = smoothstep(0.48 - 0.18 * max(moist, diurnal.x * 0.65), 0.78, patches);
    // Keep a thin layer over open ground too. Wind and weather determine its
    // shape and lifetime, while terrain only increases the local extinction.
    float cover = mix(0.38, 1.0, patchCover);
    float thickness = (6.0 + 3.0 * diurnal.x + 3.0 * moist) * (0.65 + 0.7 * cover);
    // Exposed slopes retain less of the extra density associated with hollows.
    float retention = 1.0 - smoothstep(6.0, 26.0, downhill - 0.5 * min(relief, 24.0));
    // Nearby cells clear together over minutes. Offset the 180-second cycle
    // by region so distant valleys do not all fade out at the same time.
    float phase = TWO_PI * (20.0 * clock + fogPatch(grid / 32.0, 15));
    float clearing = 1.0 - smoothstep(-0.99, -0.80, cos(phase));
    float persistence = 1.0 - clearing * (1.0 - max(moist, diurnal.x * 0.75));
    float extinction = cover * persistence * diurnalScale * float(FOG_DENSITY)
                     * (0.0012 + 0.005 * moist + 0.0114 * basin * retention);
    float floorY = float(ground) / 16.0 - cameraPositionFract.y;
    imageStore(exposureImg, fogTexel, vec4(floorY, thickness, extinction, 1.0));
    if (extinction > 0.0) {
        atomicMin(FOG_BOTTOM, int(floor(floorY)) - 3);
        atomicMax(FOG_TOP, int(ceil(floorY + thickness)) + 2);
    }
    #endif
}
