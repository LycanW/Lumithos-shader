#include "/program/IrisBindings.glsl"
#include "/lib/lighting/EmitterOrder.glsl"
#include "/lib/lighting/EmitterScratch.glsl"
layout(local_size_x = 128) in;
#include "/lib/lighting/EmitterScan.glsl"
const ivec3 workGroups = ivec3(512, 1, 1);

void main() {
    uint coarse = COARSE_COUNT;
    if (coarse <= MAX_SCENE_LIGHTS) return;
    uint bucket = gl_WorkGroupID.x;
    uint first = COARSE_BASE(bucket);
    uint base = lightList.pending[bucket];
    uint end = bucket + 1u == CLAIM_BUCKETS ? lightList.lightCount : lightList.pending[bucket+1u];
    if (base >= MAX_SCENE_LIGHTS || end == base) return;
    uint word = gl_GlobalInvocationID.x;
    uvec2 mask = CLAIM_AT(word);
    uint n = uint(bitCount(mask.x) + bitCount(mask.y));
    uint src = first + emitterExclusiveScan(n);
    uint kept = 0u;
    for (uint i = 0u; i < n; ++i) kept += uint(CLAIM_OWNER(src+i) != 0u);
    barrier();
    uint dst = base + emitterExclusiveScan(kept);
    for (uint i = 0u; i < 2u; ++i) {
        uint bits = mask[i];
        while (bits != 0u && dst < MAX_SCENE_LIGHTS) {
            uint key = word*64u + i*32u + uint(findLSB(bits));
            bits &= bits-1u;
            uint list = CLAIM_OWNER(src++);
            if (list == 0u) continue;
            if (dst+1u == MAX_SCENE_LIGHTS && lightList.lightCount > MAX_SCENE_LIGHTS)
                lightList.claimLimit = key;
            lightList.lights[dst].posAndPower = vec4(vec3(claimVoxel(key)) + 0.5, 0.0);
            lightList.shapes[dst++].y = list;
        }
    }
}
