#ifndef LIB_TERRAIN_GRID_GLSL
#define LIB_TERRAIN_GRID_GLSL
#include "/fx/lib/FrameControl.glsl"

uint terrainHashMix(uint h) {
    h = (h ^ (h >> 16u)) * 0x21f0aaadu;
    return h ^ (h >> 15u);
}

// Existing hosts keep terrain fog unless they explicitly select the haze-only path.
#if defined(TERRAIN_FOG) && !defined(LUMI_FOG_NO_TERRAIN_MEDIUM)
    #define LUMI_FOG_TERRAIN_GRID
#endif

#if defined(LUMI_FOG_TERRAIN_GRID) || defined(DISTANT_HORIZONS) || (defined(WATER_CAUSTICS) && defined(LUMITHOS_OVERWORLD))
#define TERRAIN_WORD(i) lumiFrame.terrainRecords[uint(i) >> 2u][uint(i) & 3u]
#endif

#ifdef DISTANT_HORIZONS
const uint lodLightSlots = 32768u;
const uint lodRegionWords = 2048u;
#define LOD_LIGHT_SAMPLE(i) TERRAIN_WORD(i)
#define LOD_LIGHT_REGION(i) TERRAIN_WORD(lodLightSlots + (i))
#endif

#ifdef LUMI_FOG_TERRAIN_GRID
const int fogGridSide = 64;
const int fogCellCount = fogGridSide * fogGridSide;
const int fogMissing = -1000000;
const int fogLodBias = 16384;
const float fogRange = 224.0;
// Heights are signed sixteenths relative to cameraPositionInt.y. The optional
// LOD region always starts at byte zero, including in dimensions without fog.
#ifdef DISTANT_HORIZONS
const int fogHeightWord = int(lodLightSlots + lodRegionWords);
#else
const int fogHeightWord = 0;
#endif
const int fogLayerRecord = (fogHeightWord + fogCellCount) / 4;
const int fogBoundsRecord = fogLayerRecord + fogCellCount;
#define FOG_HEIGHT(i) TERRAIN_WORD(fogHeightWord + int(i))
#define FOG_BOTTOM lumiFrame.terrainRecords[fogBoundsRecord].x
#define FOG_TOP    lumiFrame.terrainRecords[fogBoundsRecord].y

// Layer components: camera-relative ground height, thickness, extinction and valid weight.
vec4 readFogLayer(int cell) {
    return intBitsToFloat(lumiFrame.terrainRecords[fogLayerRecord + cell]);
}

void writeFogLayer(int cell, vec4 layer) {
    lumiFrame.terrainRecords[fogLayerRecord + cell] = floatBitsToInt(layer);
}

vec2 fogGridPosition(vec2 relativeXZ) {
    return (vec2(cameraPositionInt.xz & 7) + cameraPositionFract.xz + relativeXZ) * 0.125 + 32.0;
}

int fogCellIndex(ivec2 cell) { return cell.x + fogGridSide * cell.y; }

void captureFogGround(vec3 worldPos, bool lod) {
    ivec2 cell = ivec2(floor(fogGridPosition(worldPos.xz)));
    if (abs(worldPos.y) > fogRange + 64.0 || any(lessThan(cell, ivec2(0))) ||
        any(greaterThanEqual(cell, ivec2(fogGridSide)))) return;
    int y = int(round((worldPos.y + cameraPositionFract.y) * 16.0));
    // A vanilla observation wins over every LOD sample in the same column.
    atomicMax(FOG_HEIGHT(fogCellIndex(cell)), lod ? y - fogLodBias : y);
}
#endif

#ifdef TERRAIN_FOG
// Diurnal radiation-fog rhythm on the circular sunAngle [0, 1) cycle (0.0 = 06:00 sunrise,
// 0.25 = 12:00 noon, 0.50 = 18:00 sunset, 0.75 = 00:00 midnight):
//   x = pre-dawn / early-morning radiation fog peak (~05:00, fades smoothly through late morning)
//   y = gentle sunset evening haze (~18:00, much drier and lighter than dawn)
vec2 fogDiurnalFactors() {
    float morningMist = exp(-2.6 * (1.0 - cos(TWO_PI * (sunAngle - 0.96))));
    float eveningHaze = exp(-7.5 * (1.0 - cos(TWO_PI * (sunAngle - 0.50))));
    return vec2(morningMist, eveningHaze);
}
#endif
#endif
