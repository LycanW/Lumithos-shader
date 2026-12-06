#include "/lib/TerrainGrid.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
const ivec3 workGroups = ivec3(8, 8, 1);

#ifdef TERRAIN_FOG
int groundAt(ivec2 cell) {
    if (any(lessThan(cell, ivec2(0))) || any(greaterThanEqual(cell, ivec2(fogGridSide)))) return fogMissing;
    int y = FOG_HEIGHT(fogCellIndex(cell));
    return y != fogMissing && y < -fogLodBias / 2 ? y + fogLodBias : y;
}

float fogRandom(ivec2 cell, int mask) {
    uvec2 p = uvec2(cell & mask);
    uint h = p.x * 0x9e3779b9u ^ p.y * 0x85ebca6bu;
    h = (h ^ (h >> 16u)) * 0x21f0aaadu;
    return float(h ^ (h >> 15u)) * (1.0 / 4294967296.0);
}

float fogPatch(vec2 p, int mask) {
    ivec2 i = ivec2(floor(p));
    vec2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(fogRandom(i, mask), fogRandom(i + ivec2(1,0), mask), f.x),
               mix(fogRandom(i + ivec2(0,1), mask), fogRandom(i + 1, mask), f.x), f.y);
}
#endif

void main() {
    #ifdef TERRAIN_FOG
    ivec2 cell = ivec2(gl_GlobalInvocationID.xy);
    int index = fogCellIndex(cell);
    int ground = groundAt(cell);
    if (ground == fogMissing) {
        writeFogLayer(index, vec4(0.0));
        return;
    }
    // Opposing banks distinguish a depression from a single hillside or ridge.
    const ivec2 axes[4] = ivec2[4](ivec2(6,0), ivec2(0,6), ivec2(4,4), ivec2(4,-4));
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
    vec2 drift = vec2(512.0, 0.0) * (frameTimeCounter / 3600.0);
    float patches = 0.72 * fogPatch((grid - drift) / 8.0, 63)
                  + 0.28 * fogPatch((grid.yx - drift.yx) / 4.0, 127);
    float basin = smoothstep(1.0, 16.0, relief);
    float moist = max(rainStrength, wetness);
    float cover = smoothstep(0.48 - 0.18 * moist - 0.13 * basin, 0.78, patches);
    float thickness = (2.5 + min(relief, 22.0) * 0.47 + 3.0 * moist) * (0.65 + 0.7 * cover);
    // Cold air drains off exposed crests, but a valley can slope gently along its length.
    float retention = 1.0 - smoothstep(6.0, 26.0, downhill - 0.5 * min(relief, 24.0));
    float extinction = cover * retention * (0.0006 + 0.005 * moist + 0.012 * basin);
    float floorY = float(ground) / 16.0 - cameraPositionFract.y;
    writeFogLayer(index, vec4(floorY, thickness, extinction, 1.0));
    if (extinction > 0.0) {
        atomicMin(FOG_BOTTOM, int(floor(floorY)) - 3);
        atomicMax(FOG_TOP, int(ceil(floorY + thickness)) + 2);
    }
    #endif
}
