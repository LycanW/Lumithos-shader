#ifndef SHADOW_ENTITY_PROGRAM
#include "/lib/EmitterAtlas.glsl"
#endif
#ifdef VOXEL_EMITTER_LIST
#include "/lib/EmitterOrder.glsl"

// The claim bit deduplicates all faces and both geometry paths. Counts
// are per bucket, so the set that fits never depends on vertex arrival.
void registerEmissiveVoxel(uint slot) {
    uint key = claimKey(slot);
    uint bit = 1u << (key & 31u);
    uint old = atomicOr(CLAIM_AT(key >> 6u)[(key >> 5u) & 1u], bit);
    if ((old & bit) == 0u) atomicAdd(lightList.pending[key >> CLAIM_BUCKET_BITS], 1u);
}
#endif

#include "/fx/lib/SceneVoxelization.glsl"
