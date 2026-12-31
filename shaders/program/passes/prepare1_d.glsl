layout(local_size_x = 128) in;
#include "/program/IrisBindings.glsl"
#include "/lib/lighting/EmitterOrder.glsl"
#include "/lib/lighting/EmitterScan.glsl"
const ivec3 workGroups = ivec3(512, 1, 1);

// Enumerate in world-key order. The limit is applied once to this global
// prefix, including when a single bucket straddles the end of the table.
void main() {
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
