// An oversubscribed claim list is compacted by the same measurement
// that supplies flux, masks and area. No second texel search here.
#include "/program/IrisBindings.glsl"
#include "/lib/lighting/EmitterOrder.glsl"
#include "/lib/lighting/EmitterScratch.glsl"
layout(local_size_x = 128) in;
#include "/lib/lighting/EmitterScan.glsl"
const ivec3 workGroups = ivec3(512, 1, 1);

void main() {
    if (lightList.lightCount <= MAX_SCENE_LIGHTS) return;
    uint bucket = gl_WorkGroupID.x;
    uint base = COARSE_BASE(bucket);
    uint end = bucket + 1u == CLAIM_BUCKETS ? lightList.lightCount : COARSE_BASE(bucket+1u);
    if (end == base) return;
    uint word = gl_GlobalInvocationID.x;
    uvec2 mask = CLAIM_AT(word);
    uint src = base + emitterExclusiveScan(uint(bitCount(mask.x) + bitCount(mask.y)));
    uint kept = 0u;
    for (uint i = 0u; i < 2u; ++i) {
        uint bits = mask[i];
        while (bits != 0u) {
            uint link = CLAIM_OWNER(src);
            while (link != 0u && link != MOMENT_SPILL && MOMENT_UNIT(link) == 0u)
                link = MOMENT_NEXT(link);
            CLAIM_OWNER(src++) = link;
            kept += uint(link != 0u);
            bits &= bits-1u;
        }
    }
    if (kept != 0u) atomicAdd(lightList.pending[bucket],kept);
}
