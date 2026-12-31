#ifndef LUMI_SCENE_PUBLICATION_GLSL
#define LUMI_SCENE_PUBLICATION_GLSL

#include "/lib/lighting/EmitterPublication.glsl"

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

#endif
