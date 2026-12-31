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

void writeSceneTint(uint slot, uint packedTint) {
    // Give the tinted base precedence over untinted overlays. Within a
    // class reduce sky and tint in one operation, independent of face order.
    atomicMax(surfacePool.surfaces[slot].tintAndSky, packedTint);
}


// The compact record, if present, is the tail. Every additional
// material on the same supporting plane has its own original UVs.
// Before publication meta.y holds the flags. Afterwards the descriptor
// owns the flags and the same word links to the next material.
bool publishFace(uint slot, uint f, uint desc, uint tint) {
    #ifdef LUMI_TERRAIN_QUADS
        if (atomicCompSwap(surfacePool.surfaces[slot].face[f], 0u, desc) != 0u) return false;
    #else
        FACE_DATA(faceRecord(desc), 2u).y = atomicExchange(surfacePool.surfaces[slot].face[f], desc);
    #endif
    imageStore(voxelGridImg, sceneCell(slot), uvec4(CELL_TERRAIN));
    writeSceneTint(slot, tint);
    #ifdef VOXEL_EMITTER_LIST
        if (extendedFace(desc) || faceEmissionLevel(desc) != 0u) {
            registerEmissiveVoxel(slot);
        } else {
            atomicOr(CUBE_CLAIM(slot >> 6u)[(slot >> 5u) & 1u], 1u << (slot & 31u));
        }
    #endif
    return true;
}
