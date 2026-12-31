#extension GL_KHR_shader_subgroup_basic : require
#extension GL_KHR_shader_subgroup_shuffle : require
#extension GL_KHR_shader_subgroup_vote : require
#extension GL_KHR_shader_subgroup_ballot : require
#define LUMI_TERRAIN_QUADS

#define STAGE_VOXEL_GRID_WRITE
#include "/program/IrisBindings.glsl"
#include "/lib/scene/SceneGeo.glsl"
#include "/lib/scene/ShadowVertex.glsl"
#include "/lib/scene/TerrainGrid.glsl"
#define WRITE_WATER_BEAMS
#include "/lib/translucency/WaterBeamField.glsl"

uniform sampler2D gtexture;
uniform int renderStage;
in vec4 at_midBlock;
in vec2 mc_Entity;

out vec2 gTexCoord;
out vec4 gColor;
flat out int gNeedTex;
flat out int gIsWater;

vec3 vVoxelPos[3];
vec2 vTexCoord[3];
vec4 vColor[3];
float vSkyLight[3];

vec3 fourthPosition;
vec4 fourthAttribute;
vec3 fourthTint;
vec3 sourceEmission;
bool sourceQuad;

#include "/lib/scene/SceneVoxelization.glsl"

void main() {
    vec3 p0;
    float sky;
    readShadowVertex(p0, gTexCoord, sky);
    gColor = gl_Color;
    int material = int(mc_Entity.x + 0.5);
    gNeedTex = int(renderStage != MC_RENDER_STAGE_TERRAIN_SOLID || material == 10002);
    gIsWater = int(renderStage == MC_RENDER_STAGE_TERRAIN_TRANSLUCENT && material == 10001);

    // Iris also uses shadow_cutout and shadow_water for non-terrain block draws.
    if (renderStage != MC_RENDER_STAGE_TERRAIN_SOLID && renderStage != MC_RENDER_STAGE_TERRAIN_CUTOUT &&
        renderStage != MC_RENDER_STAGE_TERRAIN_CUTOUT_MIPPED && renderStage != MC_RENDER_STAGE_TERRAIN_TRANSLUCENT) return;
    gColor.a = 1.0; // Separate terrain AO is not texture coverage in the shadow map.

    // Sodium terrain on the tested driver presents each indexed quad in four consecutive lanes.
    // Lanes 0 and 2 register triangles (0,1,2) and (2,3,0), with the original winding.
    uint lane = gl_SubgroupInvocationID;
    uint quad = lane & ~3u;
    uint next = quad | ((lane + 1u) & 3u);
    uint last = quad | ((lane + 2u) & 3u);
    vec3 p1 = subgroupShuffle(p0, next);
    vec3 p2 = subgroupShuffle(p0, last);
    #if defined(WATER_CAUSTICS) && defined(LUMITHOS_OVERWORLD)
        if ((lane & 3u) == 0u && gIsWater != 0 && gl_Normal.y > 0.5) {
            // Fluid faces cover a block (or a merged rectangle). Use the
            // geometric top, independent of the sky lightmap or shadow caster.
            vec3 a = voxelToWorldPos(p0), b = voxelToWorldPos(p2);
            ivec2 lo = max(waterHeightCell(min(a.xz, b.xz) + 0.001), ivec2(0));
            ivec2 hi = min(waterHeightCell(max(a.xz, b.xz) - 0.001), ivec2(63));
            int height = 1048576 + int(round((0.5 * (a.y + b.y) + cameraPositionFract.y) * 64.0));
            for (int z = lo.y; z <= hi.y; ++z) for (int x = lo.x; x <= hi.x; ++x)
                atomicMax(WATER_HEIGHT(ivec2(x, z)), height);
        }
    #endif
    #ifdef LUMI_FOG_TERRAIN_GRID
        if ((lane & 3u) == 0u && gl_Normal.y > 0.75 && sky > 0.45 &&
            (renderStage == MC_RENDER_STAGE_TERRAIN_SOLID || gIsWater != 0) && material != 10002)
            captureFogGround(voxelToWorldPos((p0 + p2) * 0.5), false);
    #endif
    #ifdef VOXEL_SCENE_ACTIVE
    vec3 lo, hi;
    bool owner = (lane & 1u) == 0u;
    bool overlaps = triangleOverlapsVoxelGrid(p0, p1, p2, lo, hi);
    if (!subgroupAny(owner && overlaps)) return;

    float emission = material == 10001 ? 0.0 : clamp(at_midBlock.w, 0.0, 15.0);
    vec4 attr = vec4(gTexCoord, sky, emission);
    vec4 attr1 = subgroupShuffle(attr, next);
    vec4 attr2 = subgroupShuffle(attr, last);
    vec4 color1 = subgroupShuffle(gColor, next);
    vec4 color2 = subgroupShuffle(gColor, last);
    uint prev = quad | ((lane + 3u) & 3u);
    uvec4 activeLanes = subgroupBallot(true);
    sourceQuad = subgroupBallotBitExtract(activeLanes, next)
              && subgroupBallotBitExtract(activeLanes, last)
              && subgroupBallotBitExtract(activeLanes, prev);
    fourthPosition = subgroupShuffle(p0, prev);
    fourthAttribute = subgroupShuffle(attr, prev);
    fourthTint = subgroupShuffle(gColor.rgb, prev);
    if (!owner || !overlaps) return;

    vVoxelPos = vec3[3](p0, p1, p2);
    vTexCoord = vec2[3](gTexCoord, attr1.xy, attr2.xy);
    vSkyLight = float[3](sky, attr1.z, attr2.z);
    vColor = vec4[3](gColor, color1, color2);
    sourceEmission = vec3(emission, attr1.w, attr2.w);
    uint emissive4 = uint(round(max(emission, max(attr1.w, attr2.w))));
    voxelizeTriangle(lo, hi, gIsWater != 0, false, emissive4);
    #endif
}
