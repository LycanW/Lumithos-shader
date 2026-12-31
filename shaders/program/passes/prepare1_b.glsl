#include "/program/IrisBindings.glsl"
#include "/lib/lighting/EmitterOrder.glsl"
#include "/lib/lighting/EmitterMeasure.glsl"
layout(local_size_x = 128) in;
const ivec3 workGroups = ivec3(512, 1, 1);

void main() {
    if (lightList.lightCount <= MAX_SCENE_LIGHTS) return;
    uint word = gl_GlobalInvocationID.x;
    uvec2 mask = CLAIM_AT(word), kept = uvec2(0u);
    if (mask == uvec2(0u)) return;
    for (uint i = 0u; i < 2u; ++i) {
        uint bits = mask[i];
        while (bits != 0u) {
            uint bit = uint(findLSB(bits));
            bits &= bits-1u;
            uint slot = voxelLinearIndex(claimVoxel(word*64u+i*32u+bit));
            if (voxelEmits(slot)) kept[i] |= 1u << bit;
        }
    }
    CLAIM_AT(word) = kept;
    if (kept != uvec2(0u))
        atomicAdd(lightList.pending[gl_WorkGroupID.x],uint(bitCount(kept.x) + bitCount(kept.y)));
}
