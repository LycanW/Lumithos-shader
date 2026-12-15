
// One-time initialization of direct-addressed SurfaceVoxel pool, voxelGridImg,
// O(1) 3-Cascade Radiance Cache clipmap, and worklist buffers.
#define STAGE_VOXEL_GRID_WRITE
#define STAGE_BRICK_WRITE
#define STAGE_SUPER_WRITE
#define STAGE_CACHE_PUBLISH
#include "/lib/Resources.glsl"

#if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1
#define NUBIS_WRITE_DOMAIN
#include "/fx/lib/NubisDomain.glsl"
#define SCREEN_CLOUD_TILES_WRITE
#include "/fx/lib/ScreenCloudTiles.glsl"
#endif

layout(local_size_x = 8, local_size_y = 8, local_size_z = 8) in;
const ivec3 workGroups = ivec3(20, 12, 20); // exact 160 x 96 x 160 = 2,457,600 threads

#include "/lib/EmitterAtlas.glsl"

#include "/fx/lib/VoxelOccupancy.glsl"

void main() {
    if (all(equal(gl_GlobalInvocationID, uvec3(0)))) lightList.atlasLayout = ivec4(0);
    ivec3 v = ivec3(gl_GlobalInvocationID.xyz);
    if (!inVoxelBounds(v)) return;

    imageStore(voxelGridImg, v, uvec4(0u));
    uint maskSlot = voxelLinearIndex(v);
    if (maskSlot < 600u) headers[maskSlot] = uvec4(0u);
    if (maskSlot < 38400u) prevMask[maskSlot] = uvec4(0u);
    if (all(lessThan(v, ivec3(BRICK_RES_XZ, BRICK_RES_Y, BRICK_RES_XZ)))) {
        imageStore(brickOccImg, v, uvec4(0u));
    }
    if (all(lessThan(v, ivec3(SUPER_RES_XZ, SUPER_RES_Y, SUPER_RES_XZ)))) {
        imageStore(superOccImg, v, uvec4(0u));
    }
    uint slot = voxelLinearIndex(v);
    for (int f = 0; f < 6; ++f) surfacePool.surfaces[slot].face[f] = 0u;
    surfacePool.surfaces[slot].tintAndSky = 0u;
    surfacePool.surfaces[slot].primHead   = PRIM_END;

    #ifdef ENTITY_REFLECTIONS_ENABLED
        ENTITY_HEAD(slot) = PRIM_END;
        if (slot < MAX_ENTITY_PRIMITIVES) ENTITY_OCCUPIED_SLOT(slot) = TOTAL_VOXELS;
        if (slot < ENTITY_BRICK_WORDS) ENTITY_BRICK_BITS(slot) = 0u;
        if (slot < ENTITY_SUPER_WORDS) ENTITY_SUPER_BITS(slot) = 0u;
        #ifdef ENTITY_REFLECTION_HISTORY
            if (slot < 2u * ENTITY_POSE_WORDS) ENTITY_POSE_BITS_AT(slot) = 0u;
        #endif
    #endif

    if (slot < SC_TOTAL_SLOTS) {
        scClearEntry(slot);
        SC_WORK_WORD(slot) = 0u;
    }
    #if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
    if (slot < 2u * cloudPageCount) cloudTiles.words[slot] = 0u;
    if (slot == 0u) {
        cloudTiles.fullCommand = uvec4(0u);
        cloudTiles.partialCommand = uvec4(0u);
    }
    #endif
    if (slot == 0u) {
        #if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1
        for (int i = 0; i < cloudFrames; ++i) nubisFrames[i].viewport = ivec4(-1);
        nubisWeatherValid = 0;
        #endif
        primPool.primCount = 0u;
        lightList.lightCount = 0u;
        lightList.hasMaterialLight = 0u;
        #ifdef ENTITY_REFLECTIONS_ENABLED
            primPool.entityPrimCount = 0u;
            entityPool.texelCount = 0u;
            entityPool.heldLightMoments[0] = ivec4(0);
            entityPool.heldLightMoments[1] = ivec4(0);
        #endif
    }
}
