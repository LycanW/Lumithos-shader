#extension GL_ARB_shader_draw_parameters : require
#extension GL_KHR_shader_subgroup_basic : require
#extension GL_KHR_shader_subgroup_shuffle : require
#extension GL_KHR_shader_subgroup_vote : require
#extension GL_KHR_shader_subgroup_ballot : require
#include "/lib/scene/TerrainAssembly.glsl"
#include "/lib/frame/ShadowProjection.glsl"

uniform mat4 modelViewMatrix;
uniform mat4 projectionMatrix;
uniform vec3 chunkOffset;
uniform int renderStage;
in vec3 vaPosition;
in vec3 vaNormal;
in vec4 vaColor;
in vec2 vaUV0;
in ivec2 vaUV2;
in vec2 mc_midTexCoord;
in vec4 at_midBlock;
in vec2 mc_Entity;

out vec2 gTexCoord;
out vec4 gColor;
flat out int gNeedTex;
flat out int gIsWater;

void main() {
    vec3 relative = vaPosition + chunkOffset;
    vec4 view = modelViewMatrix * vec4(relative, 1.0);
    gl_Position = projectionMatrix * view;
    gl_Position.xy = distortShadowXY(gl_Position.xy);
    gl_Position.z *= 0.5;

    bool solid = renderStage == MC_RENDER_STAGE_TERRAIN_SOLID;
    bool trans = renderStage == MC_RENDER_STAGE_TERRAIN_TRANSLUCENT;
    bool cut = renderStage == MC_RENDER_STAGE_TERRAIN_CUTOUT;
    bool mipped = renderStage == MC_RENDER_STAGE_TERRAIN_CUTOUT_MIPPED;
    int material = int(mc_Entity.x + 0.5);
    gNeedTex = int(!solid || material == 10002);
    gIsWater = int(trans && material == 10001);
    gColor = vaColor;
    gTexCoord = vaUV0;
    if (!solid && !trans && !cut && !mipped) return;

    // Core terrain attributes still include Sodium's one-step UV bias.
    vec2 shrink = 1.0 / 32768.0 - terrainInset(1.0 / vec2(sceneAtlasSize()));
    gTexCoord += mix(shrink, -shrink, lessThan(vaUV0, mc_midTexCoord));
    gColor.a = 1.0;
    // Cull whole regions only. A vertex outside the grid can belong to
    // a face crossing the grid. A section spans [-8,24) in Sodium.
    const vec3 regionSize = vec3(128, 64, 128);
    if (any(greaterThan(chunkOffset, vec3(300.0))) ||
        any(lessThan(chunkOffset + regionSize, vec3(-300.0)))) return;
    uvec3 r = uvec3(ivec3(floor(chunkOffset / regionSize))) & uvec3(7u, 15u, 7u);
    uint region = r.x | (r.y << 3u) | (r.z << 7u);
    uint layer = trans ? 3u : (cut ? 2u : uint(mipped));
    uint index = uint(gl_VertexID);
    uint drawStart = uint(gl_BaseVertexARB);
    uint corner = (index - drawStart) & 3u;
    uint anchor = index - corner;
    uint face = anchor >> 2u;
    uint pageKey = 0x80000000u | (layer << 29u) | (region << 19u) | (face >> 6u);
    uint flags = material == 10001 ? 0u : uint(round(clamp(at_midBlock.w, 0.0, 15.0)));
    if (trans) flags |= TERRAIN_TRANSLUCENT;
    if (gIsWater != 0) flags |= TERRAIN_WATER;
    if (gIsWater != 0 && vaNormal.y > 0.5) flags |= TERRAIN_WATER_TOP;
    if (vaNormal.y > 0.75 && decodeLightmapChannel(float(vaUV2.y)) > 0.45 &&
        (solid || gIsWater != 0) && material != 10002) flags |= TERRAIN_GROUND;
    vec3 position = worldToVoxelPos(relative);
    uint tintSky = packUnorm4x8(vec4(gColor.rgb, 0.0)) | (uint(vaUV2.y) << 24u);
    TerrainVertex v = TerrainVertex(position, gTexCoord, tintSky, flags);

    // Only use inline assembly after proving identity AND corner order.
    // The first shuffle never names an inactive source, even on a tail.
    uint lane = gl_SubgroupInvocationID, base = lane & ~3u;
    uvec4 live = subgroupBallot(true);
    uint peer = subgroupBallotBitExtract(live, base) ? base : lane;
    uvec4 identity = uvec4(pageKey, anchor, drawStart, uint(gl_DrawIDARB));
    uvec4 leader = subgroupShuffle(identity, peer);
    uvec4 valid = subgroupBallot(leader == identity && corner == (lane & 3u));
    bool together = ((valid[base >> 5u] >> (base & 31u)) & 15u) == 15u;
    uint token = INVALID_TERRAIN;
    if (!together || lane == base) token = terrainToken(pageKey, face);
    token = subgroupShuffle(token, together ? base : lane);
    if (token == INVALID_TERRAIN) return;
    if (together) assembleTerrainFace(token, v);
    else stageTerrainCorner(token, corner, v);
}
