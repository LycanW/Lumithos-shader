
// One-time initialization of direct-addressed SurfaceVoxel pool, voxelGridImg,
// surface hash cache and worklist buffers.
#define STAGE_VOXEL_GRID_WRITE
#define STAGE_BRICK_WRITE
#define STAGE_SUPER_WRITE
#include "/program/IrisBindings.glsl"
#include "/lib/cache/SurfaceCacheStorage.glsl"
#include "/lib/sampling/SamplingStorage.glsl"
#include "/lib/scene/SceneReset.glsl"

#if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1
#define NUBIS_WRITE_DOMAIN
#include "/fx/lib/NubisDomain.glsl"
#define SCREEN_CLOUD_TILES_WRITE
#include "/fx/lib/ScreenCloudTiles.glsl"
#endif

layout(local_size_x = 8, local_size_y = 8, local_size_z = 8) in;
const ivec3 workGroups = ivec3(20, 12, 20); // exact 160 x 96 x 160 = 2,457,600 threads

#include "/lib/lighting/EmitterAtlas.glsl"

#include "/lib/scene/VoxelOccupancy.glsl"

#define WRITE_FRAME_ATLAS
#include "/lib/frame/FrameAtlas.glsl"

float waterHash12(vec2 p) {
    vec3 p3 = fract(vec3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

// Wave coordinates repeat after WATER_NOISE_CELLS in each direction.
// One texel per cell, independent of the camera, time and wave octave.
void initWaveLattice(ivec2 cell) {
    vec2 lo = vec2(cell);
    vec2 hi = vec2((cell + 1) & (WATER_NOISE_CELLS - 1));
    vec4 h = vec4(waterHash12(lo), waterHash12(vec2(hi.x, lo.y)),
                  waterHash12(vec2(lo.x, hi.y)), waterHash12(hi));
    imageStore(exposureImg, waveLatticeOrigin + cell, h);
}

void main() {
    if (all(equal(gl_GlobalInvocationID, uvec3(0)))) {
        lightList.atlasLayout = ivec4(0);
        lightList.emitterRevision = 0u;
        lightList.claimLimit = 0xffffffffu;
        EMITTER_SET_SIZE = 0u;
        EMITTER_MEMBERSHIP_REVISION = 0u;
        scCache.jobCount = 0u;
    }
    ivec3 v = ivec3(gl_GlobalInvocationID.xyz);
    if (v.y == 0 && all(lessThan(v.xz, ivec2(WATER_NOISE_CELLS)))) initWaveLattice(v.xz);
    if (!inVoxelBounds(v)) return;

    imageStore(voxelGridImg, v, uvec4(0u));
    uint slot = voxelLinearIndex(v);
    if (slot < uint(VOXEL_SUPER_COUNT)) headers[slot] = uvec4(0u);
    if (slot < uint(VOXEL_BRICK_COUNT)) {
        prevMask[slot] = uvec4(0u);
        boxes[slot] = 0u;
    }
    if (all(lessThan(v, ivec3(BRICK_RES_XZ, BRICK_RES_Y, BRICK_RES_XZ)))) {
        imageStore(brickOccImg, v, uvec4(0u));
    }
    if (all(lessThan(v, ivec3(SUPER_RES_XZ, SUPER_RES_Y, SUPER_RES_XZ)))) {
        imageStore(superOccImg, v, uvec4(0u));
    }
    resetEmitterIndex(slot);
    if (slot < 128u) lightList.emitMacroMask[slot] = 0u;
    resetSurface(slot);

    #ifdef ENTITY_REFLECTIONS_ENABLED
        ENTITY_HEAD(slot) = PRIM_END;
        if (slot < MAX_ENTITY_PRIMITIVES) ENTITY_OCCUPIED_SLOT(slot) = TOTAL_VOXELS;
        resetEntityOccupancy(slot);
        #ifdef ENTITY_REFLECTION_HISTORY
            if (slot < 2u * ENTITY_POSE_WORDS) ENTITY_POSE_BITS_AT(slot) = 0u;
        #endif
    #endif

    if (slot < SC_TOTAL_SLOTS) {
        scClearEntry(slot);
        SC_ACCUM(slot) = uvec4(0u);
        SC_REQUEST(slot) = 0u;
    }
    {
        uint linear = voxelLinearIndex(v);
        lumResetSamplingStorageAt(linear, uint(VOXEL_RES_XZ * VOXEL_RES_Y * VOXEL_RES_XZ));
    }
    #if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
    if (slot < 2u * cloudPageCount) cloudTiles.words[slot] = 0u;
    if (slot == 0u) {
        cloudTiles.frameStamp = 0u;
        cloudTiles.fullCount = 0u;
        cloudTiles.partialCount = 0u;
    }
    #endif
    if (slot == 0u) {
        #if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1
        for (int i = 0; i < cloudFrames; ++i) nubisFrames[i].viewport = ivec4(-1);
        nubisWeatherValid = 0;
        #endif
        resetPrimitiveCounters();
    }
}
