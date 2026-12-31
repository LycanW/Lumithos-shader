#ifndef LIB_EMITTER_ORDER_GLSL
#define LIB_EMITTER_ORDER_GLSL
#include "/lib/lighting/EmitterStorage.glsl"

// Use the low 22 bits of a world-space linear address. The entire moving
// volume is a contiguous interval of only 160*96*160 addresses, so this is
// one-to-one inside the capture and stable when the camera crosses a cell.
const uint CLAIM_BITS = 22u; // ceil(log2(160*96*160))
const uint CLAIM_MASK = (1u << CLAIM_BITS) - 1u;
const uint CLAIM_HALF = CLAIM_BITS / 2u;
const uint CLAIM_BUCKET_BITS = 13u; // 512 groups, each with 128 pairs of words
const uint CLAIM_BUCKETS = 1u << (CLAIM_BITS - CLAIM_BUCKET_BITS);
const uint CLAIM_PAIRS = 1u << (CLAIM_BITS - 6u);

// Capture owns the first 512 KiB of the triangle pool through prepare1_d.
// prepare2 then replaces the bits with the actual emitter geometry.
#define CLAIM_AT(i) EMITTER_TRI(i)

uint claimOrigin() {
    uvec3 p = uvec3(cameraPositionInt);
    return p.x + uint(VOXEL_RES_XZ) * (p.z + uint(VOXEL_RES_XZ) * p.y);
}

uint claimKey(uint slot) {
    uint world = (slot + claimOrigin()) & CLAIM_MASK;
    // Fold the two 11-bit halves, then scatter adjacent addresses before
    // applying the cap. Both operations are permutations, with no collisions.
    world ^= world >> CLAIM_HALF;
    return (world * 0x9e3779b9u) & CLAIM_MASK;
}

ivec3 claimVoxel(uint key) {
    uint world = (key * 0x144cbc89u) & CLAIM_MASK; // undo the odd multiplier
    world ^= world >> CLAIM_HALF;
    uint slot = (world - claimOrigin()) & CLAIM_MASK;
    uint row = slot / uint(VOXEL_RES_XZ);
    return ivec3(slot % uint(VOXEL_RES_XZ), row / uint(VOXEL_RES_XZ), row % uint(VOXEL_RES_XZ));
}

#endif
