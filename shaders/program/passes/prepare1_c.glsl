
// Emit candidates each frame. Refresh the integral rows only when requested.
#define STAGE_EMITTER_ATLAS_BUILD
#include "/lib/EmitterAtlas.glsl"

layout(local_size_x = 128) in;
#include "/lib/EmitterOrder.glsl"
#include "/lib/EmitterScan.glsl"
const ivec3 workGroups = ivec3(512, 1, 1);

// Enumerate in world-key order. The limit is applied once to this global
// prefix, including when a single bucket straddles the end of the table.
void compactCandidates() {
    uint bucket = gl_WorkGroupID.x;
    uint base = lightList.pending[bucket];
    uint end = bucket + 1u == CLAIM_BUCKETS ? lightList.lightCount : lightList.pending[bucket + 1u];
    if (base >= MAX_SCENE_LIGHTS || base == end) return;

    uint index = gl_GlobalInvocationID.x;
    uvec2 mask = CLAIM_AT(index);
    uint dst = base + emitterExclusiveScan(uint(bitCount(mask.x) + bitCount(mask.y)));
    for (uint i = 0u; i < 2u; ++i) {
        uint bits = mask[i];
        while (bits != 0u && dst < MAX_SCENE_LIGHTS) {
            uint key = index * 64u + i * 32u + uint(findLSB(bits));
            ivec3 voxel = claimVoxel(key);
            if (dst + 1u == MAX_SCENE_LIGHTS && lightList.lightCount > MAX_SCENE_LIGHTS)
                lightList.claimLimit = key;
            lightList.lights[dst++].posAndPower = vec4(vec3(voxel) + 0.5, 0.0);
            bits &= bits - 1u;
        }
    }
}

void main() {
    compactCandidates();
    if (lightList.refreshAtlas == 0u) return;
    ivec2 pixels = lightList.atlasLayout.xy;
    ivec2 cell = lightList.atlasLayout.zw;
    int row = int(gl_WorkGroupID.x);
    int first = 4 * int(gl_LocalInvocationIndex);
    uvec4 rowSums[4];
    uvec4 localSum = uvec4(0u);
    for (int i = 0; i < 4; ++i) {
        ivec2 lo = ivec2(first + i, row) * cell;
        ivec2 hi = min(lo + cell, pixels);
        if (all(lessThan(lo, hi))) {
            vec4 sum = sumEmissiveAtlasRect(lo, hi);
            ivec2 size = hi - lo;
            vec4 moment = sum * (EMITTER_ATLAS_SCALE / float(size.x * size.y));
            uvec4 q = uvec4(min(ceil(moment), vec4(EMITTER_ATLAS_SCALE)));
            localSum += q;
            if (q.w != 0u) {
                uint macroIdx = uint((row >> 3) * 64 + ((first + i) >> 3));
                atomicOr(lightList.emitMacroMask[macroIdx >> 5u], 1u << (macroIdx & 31u));
            }
        }
        rowSums[i] = localSum;
    }
    uvec4 prefix = emitterAtlasExclusiveScan(localSum);
    for (int i = 0; i < 4; ++i)
        writeEmitterAtlasSum(first + i + row * EMITTER_ATLAS_GRID, rowSums[i] + prefix);
}
