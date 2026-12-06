#ifndef LIB_TERRAIN_GRID_GLSL
#define LIB_TERRAIN_GRID_GLSL
#include "/lib/Resources.glsl"

#if defined(TERRAIN_FOG) || defined(DISTANT_HORIZONS) || (defined(WATER_CAUSTICS) && defined(LUMITHOS_OVERWORLD))
// Keep the large tables out of the GL linker's fixed-size block layout. A
// record is either four independently addressable words or one entire fog layer.
layout(std430, binding = 12) buffer TerrainGrid {
    ivec4 records[];
} terrainGrid;
#define TERRAIN_WORD(i) terrainGrid.records[uint(i) >> 2u][uint(i) & 3u]
#endif

#ifdef DISTANT_HORIZONS
const uint lodLightSlots = 32768u;
const uint lodRegionWords = 2048u;
#define LOD_LIGHT_SAMPLE(i) TERRAIN_WORD(i)
#define LOD_LIGHT_REGION(i) TERRAIN_WORD(lodLightSlots + (i))
#endif

#ifdef TERRAIN_FOG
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
#define FOG_BOTTOM terrainGrid.records[fogBoundsRecord].x
#define FOG_TOP    terrainGrid.records[fogBoundsRecord].y

// Layer components: camera-relative ground height, thickness, extinction and valid weight.
vec4 readFogLayer(int cell) {
    return intBitsToFloat(terrainGrid.records[fogLayerRecord + cell]);
}

void writeFogLayer(int cell, vec4 layer) {
    terrainGrid.records[fogLayerRecord + cell] = floatBitsToInt(layer);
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
#endif
