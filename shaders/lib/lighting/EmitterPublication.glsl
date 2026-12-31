#ifndef LUMI_EMITTER_PUBLICATION_GLSL
#define LUMI_EMITTER_PUBLICATION_GLSL

#ifndef SHADOW_ENTITY_PROGRAM
#include "/lib/lighting/EmitterAtlas.glsl"
#endif
#ifdef VOXEL_EMITTER_LIST
#include "/lib/lighting/EmitterOrder.glsl"

// The claim bit deduplicates all faces and both geometry paths. Counts
// are per bucket, so the set that fits never depends on vertex arrival.
void registerEmissiveVoxel(uint slot) {
    uint key = claimKey(slot);
    uint bit = 1u << (key & 31u);
    uint old = atomicOr(CLAIM_AT(key >> 6u)[(key >> 5u) & 1u], bit);
    if ((old & bit) == 0u) atomicAdd(lightList.pending[key >> CLAIM_BUCKET_BITS], 1u);
}

#ifdef LUMI_TERRAIN_QUADS
// Use the actual source UVs, including both halves of an unmerged quad.
// Each request covers eight cells of the integral along each axis.
void requestAtlasRegion(vec2 a, vec2 b, vec2 c) {
    ivec4 layoutInfo = lightList.atlasLayout;
    if (layoutInfo.x == 0) return;
    vec2 pixels = vec2(layoutInfo.xy);
    ivec2 lo = clamp(ivec2(floor(min(a,min(b,c))*pixels)),ivec2(0),layoutInfo.xy-1);
    ivec2 hi = clamp(ivec2(ceil(max(a,max(b,c))*pixels))-1,lo,layoutInfo.xy-1);
    ivec2 lower = lo / (8 * layoutInfo.zw), upper = hi / (8 * layoutInfo.zw);
    for (int y = lower.y; y <= upper.y; ++y) {
        uint left = 0xffffffffu << uint(lower.x & 31);
        uint right = 0xffffffffu >> uint(31 - (upper.x & 31));
        uint first = uint(y * 2 + (lower.x >> 5));
        if (upper.x >> 5 == lower.x >> 5) atomicOr(REQUEST_MASK(first),left & right);
        else {
            atomicOr(REQUEST_MASK(first),left);
            atomicOr(REQUEST_MASK(first + 1u),right);
        }
    }
}
#endif
#endif

#endif
