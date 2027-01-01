#ifndef LUMI_TERRAIN_ASSEMBLY_GLSL
#define LUMI_TERRAIN_ASSEMBLY_GLSL

#define LUMI_TERRAIN_QUADS
#define STAGE_VOXEL_GRID_WRITE
#include "/program/IrisBindings.glsl"
#include "/lib/scene/SceneGeo.glsl"
#include "/lib/surface/Lightmap.glsl"
#include "/lib/scene/TerrainGrid.glsl"
#define WRITE_WATER_BEAMS
#include "/lib/translucency/WaterBeamField.glsl"
#include "/lib/scene/TerrainCapture.glsl"

vec3 vVoxelPos[3];
vec2 vTexCoord[3];
vec4 vColor[3];
float vSkyLight[3];
vec3 fourthPosition;
vec4 fourthAttribute;
vec3 fourthTint;
vec3 sourceEmission;
bool sourceTranslucent;

#include "/lib/scene/SceneVoxelization.glsl"

TerrainVertex readTerrainLane(TerrainVertex v, uint peer) {
    vec3 p = subgroupShuffle(v.position, peer);
    vec2 uv = subgroupShuffle(v.uv, peer);
    uvec2 attributes = subgroupShuffle(uvec2(v.tintSky, v.flags), peer);
    return TerrainVertex(p, uv, attributes.x, attributes.y);
}

float terrainSky(uint tintSky) { return decodeLightmapChannel(float(tintSky >> 24u)); }
vec4 terrainColor(uint tintSky) { return vec4(unpackUnorm4x8(tintSky).rgb, 1.0); }

void publishTerrainHeight(vec3 p0, vec3 p2, uint flags) {
    #if defined(WATER_CAUSTICS) && defined(LUMITHOS_OVERWORLD)
        if ((flags & TERRAIN_WATER_TOP) != 0u) {
            vec3 a = voxelToWorldPos(p0), b = voxelToWorldPos(p2);
            ivec2 lo = max(waterHeightCell(min(a.xz, b.xz) + 0.001), ivec2(0));
            ivec2 hi = min(waterHeightCell(max(a.xz, b.xz) - 0.001), ivec2(63));
            int height = 1048576 + int(round((0.5 * (a.y + b.y) + cameraPositionFract.y) * 64.0));
            for (int z = lo.y; z <= hi.y; ++z) for (int x = lo.x; x <= hi.x; ++x)
                atomicMax(WATER_HEIGHT(ivec2(x, z)), height);
        }
    #endif
    #ifdef LUMI_FOG_TERRAIN_GRID
        if ((flags & TERRAIN_GROUND) != 0u)
            captureFogGround(voxelToWorldPos((p0 + p2) * 0.5), false);
    #endif
}

// Entry requires a complete, verified group in source order. Both paths
// use the same lane for the same source corner and the same publication bit.
void assembleTerrainFace(uint token, TerrainVertex a) {
    uint lane = gl_SubgroupInvocationID;
    uint base = lane & ~3u;
    uint take = 0u;
    if (lane == base) take = uint(claimTerrainFace(token));
    take = subgroupShuffle(take, base);
    if (take == 0u) return;

    TerrainVertex b = readTerrainLane(a, base | ((lane + 1u) & 3u));
    TerrainVertex c = readTerrainLane(a, lane ^ 2u);
    if (lane == base) publishTerrainHeight(a.position, c.position, a.flags);
#ifdef VOXEL_SCENE_ACTIVE
    vec3 lo, hi;
    bool overlaps = triangleOverlapsVoxelGrid(a.position, b.position, c.position, lo, hi);
    bool owner = (lane & 1u) == 0u;
    if (!subgroupAny(owner && overlaps)) return;
    TerrainVertex d = readTerrainLane(a, base | ((lane + 3u) & 3u));
    if (!owner || !overlaps) return;
    vVoxelPos = vec3[3](a.position, b.position, c.position);
    vTexCoord = vec2[3](a.uv, b.uv, c.uv);
    vSkyLight = float[3](terrainSky(a.tintSky), terrainSky(b.tintSky), terrainSky(c.tintSky));
    vColor = vec4[3](terrainColor(a.tintSky), terrainColor(b.tintSky), terrainColor(c.tintSky));
    fourthPosition = d.position;
    fourthAttribute = vec4(d.uv, terrainSky(d.tintSky), float(d.flags & 15u));
    fourthTint = terrainColor(d.tintSky).rgb;
    sourceEmission = vec3(uvec3(a.flags, b.flags, c.flags) & 15u);
    sourceTranslucent = (a.flags & TERRAIN_TRANSLUCENT) != 0u;
    voxelizeTriangle(lo, hi, (a.flags & TERRAIN_WATER) != 0u, false, uint(maxOf(sourceEmission)));
#endif
}

#endif
