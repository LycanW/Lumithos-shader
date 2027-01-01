#extension GL_KHR_shader_subgroup_basic : require
#extension GL_KHR_shader_subgroup_shuffle : require
#extension GL_KHR_shader_subgroup_vote : require
#extension GL_KHR_shader_subgroup_ballot : require
#include "/lib/scene/TerrainAssembly.glsl"

layout(local_size_x = 128) in;
const ivec3 workGroups = ivec3(128, 1, 1);

// A bucket is just a search index. Only the exact token can join four
// corners. The first node for each token owns the join; replays are
// checked against the original payload and never become extra faces.
void joinTerrainCorners(uint index) {
    uint lane = gl_SubgroupInvocationID;
    uint corner = lane & 3u;
    uint first = TERRAIN_START + 2u * index;
    uint token = terrainScratch.rows[first].w & 0x003fffffu;
    uint link = TERRAIN_HEAD(terrainBucket(token));
    bool seen = false;
    bool conflict = false;
    TerrainVertex v;
    bool owner = false;
    while (link != 0u) {
        uint row = TERRAIN_START + 2u * (link - 1u);
        uvec4 a = terrainScratch.rows[row], b = terrainScratch.rows[row + 1u];
        link = b.w;
        if ((a.w & 0x003fffffu) != token) continue;
        if (!owner && row != first) return;
        owner = true;
        if (((a.w >> 22u) & 3u) != corner) continue;
        TerrainVertex next = TerrainVertex(uintBitsToFloat(a.xyz), uintBitsToFloat(b.xy), b.z, a.w >> 24u);
        if (seen && (v.position != next.position || v.uv != next.uv ||
                     v.tintSky != next.tintSky || v.flags != next.flags)) conflict = true;
        v = next;
        seen = true;
    }
    uvec4 matched = subgroupBallot(seen && !conflict);
    uvec4 bad = subgroupBallot(conflict);
    uint shift = (lane & 28u);
    if (((matched[lane >> 5u] >> shift) & 15u) != 15u) {
        // A second execution of a subset of a fast quad is normal.
        if (corner == 0u && !claimedTerrainFace(token)) {
            if (((bad[lane >> 5u] >> shift) & 15u) != 0u) atomicAdd(terrainScratch.conflicts, 1u);
            else atomicAdd(terrainScratch.incomplete, 1u);
            atomicOr(primPool.captureLoss, SOURCE_INCOMPLETE_FACE);
        }
        return;
    }
    assembleTerrainFace(token, v);
}

void main() {
    uint count = min(terrainScratch.cornerCount, cornerCapacity());
    uint first = gl_WorkGroupID.x * gl_WorkGroupSize.x + gl_SubgroupID * gl_SubgroupSize + gl_SubgroupInvocationID;
    uint stride = gl_NumWorkGroups.x * gl_WorkGroupSize.x / 4u;
    for (uint i = first / 4u; i < count; i += stride) joinTerrainCorners(i);
}
