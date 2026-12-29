#ifndef SHADOW_ENTITY_PROGRAM
#include "/lib/EmitterAtlas.glsl"
#endif
#ifdef VOXEL_EMITTER_LIST
#include "/lib/EmitterStorage.glsl"
const uint EMISSIVE_VOXEL_FLAG = 0x10000000u;

void registerEmissiveVoxel(uint slot, ivec3 vCoord) {
    // Claim one candidate per voxel across faces and geometry paths.
    if ((atomicOr(surfacePool.surfaces[slot].tintAndSky, EMISSIVE_VOXEL_FLAG) & EMISSIVE_VOXEL_FLAG) == 0u) {
        uint lIdx = atomicAdd(lightList.lightCount, 1u);
        if (lIdx < MAX_SCENE_LIGHTS) {
            lightList.lights[lIdx].posAndPower = vec4(vec3(vCoord) + 0.5, 0.0);
        }
    }
}
#endif

#include "/fx/lib/SceneVoxelization.glsl"
