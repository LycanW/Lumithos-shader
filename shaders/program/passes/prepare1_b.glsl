// One owner per world key, including when several faces or spatial
// aliases claimed the same cell. The scan is over the original bit set.
#include "/program/IrisBindings.glsl"
#include "/lib/lighting/EmitterOrder.glsl"
#include "/lib/lighting/EmitterScratch.glsl"
layout(local_size_x = 128) in;
#include "/lib/lighting/EmitterScan.glsl"
const ivec3 workGroups = ivec3(512, 1, 1);

void main() {
    uint bucket = gl_WorkGroupID.x;
    uint base = COARSE_BASE(bucket);
    uint end = bucket + 1u == CLAIM_BUCKETS ? lightList.lightCount : COARSE_BASE(bucket+1u);
    if (end == base) return;
    uint word = gl_GlobalInvocationID.x;
    uvec2 mask = CLAIM_AT(word);
    uint dst = base + emitterExclusiveScan(uint(bitCount(mask.x) + bitCount(mask.y)));
    for (uint i = 0u; i < 2u; ++i) {
        uint bits = mask[i];
        while (bits != 0u) {
            uint key = word*64u + i*32u + uint(findLSB(bits));
            bits &= bits-1u;
            CLAIM_OWNER(dst++) = voxelLinearIndex(claimVoxel(key));
        }
    }
}
