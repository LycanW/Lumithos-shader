
// Per-frame hierarchical sparse clear:
// Uses last frame's L1-resident superOccTex (600B) + L2-resident brickOccTex (38KB) so ~95% of
// empty air/underground workgroups exit in 1 cached texture read without touching voxelGridImg!
#define STAGE_VOXEL_GRID_WRITE
#include "/program/IrisBindings.glsl"
#include "/lib/sampling/SamplingStorage.glsl"
#include "/lib/scene/SceneReset.glsl"
#define STAGE_POSE_RESET
#include "/lib/history/ReflectionPose.glsl"
#include "/lib/lighting/EmitterOrder.glsl"
#include "/lib/frame/RenderScale.glsl"
#include "/lib/scene/TerrainGrid.glsl"
#define WRITE_WATER_BEAMS
#include "/lib/translucency/WaterBeamField.glsl"

#define LUMI_SCRATCH_TERRAIN
#include "/lib/scene/SceneScratch.glsl"

layout(local_size_x = 8, local_size_y = 8, local_size_z = 8) in;
const ivec3 workGroups = ivec3(20, 12, 20); // exact 160 x 96 x 160

void main() {
    ivec3 v = ivec3(gl_GlobalInvocationID.xyz);
    if (!inVoxelBounds(v)) return;
    uint slot = voxelLinearIndex(v);
    if (slot < TERRAIN_START) terrainScratch.rows[slot] = uvec4(0u);
    resetEmitterIndex(slot);
    if (slot < uint(TOTAL_VOXELS / 64)) CUBE_CLAIM(slot) = uvec2(0u);
    if (slot < CLAIM_PAIRS) CLAIM_AT(slot) = uvec2(0u);
    if (slot < CLAIM_BUCKETS) lightList.pending[slot] = 0u;
    if (frameCounter == 0) {
        lumResetSamplingStorageAt(slot, uint(VOXEL_RES_XZ * VOXEL_RES_Y * VOXEL_RES_XZ));
    } else {
        lumRetireGuide(slot);
    }
    #if defined(WATER_CAUSTICS) && defined(LUMITHOS_OVERWORLD)
        if (slot < uint(64 * 64 + 160 * 160 * waterFluxLayers))
            TERRAIN_WORD(uint(waterHeightWord) + slot) = 0;
    #endif
    #ifdef DISTANT_HORIZONS
        if (slot < lodLightSlots) LOD_LIGHT_SAMPLE(slot) = 0;
        if (slot < lodRegionWords) LOD_LIGHT_REGION(slot) = 0;
    #endif
    #ifdef TERRAIN_FOG
        if (slot < uint(fogCellCount)) FOG_HEIGHT(slot) = fogMissing;
        if (slot == 0u) {
            FOG_BOTTOM = -fogMissing;
            FOG_TOP = fogMissing;
        }
    #endif

    if (v == ivec3(0)) {
        terrainScratch.cornerCount = 0u;
        terrainScratch.pageCount = 0u;
        terrainScratch.incomplete = 0u;
        terrainScratch.conflicts = 0u;
        updateRenderDispatch();
        resetPrimitiveCounters();
    }
    #ifdef ENTITY_REFLECTIONS_ENABLED
        if (slot < MAX_ENTITY_PRIMITIVES) {
            uint occupied = ENTITY_OCCUPIED_SLOT(slot);
            if (occupied != TOTAL_VOXELS) {
                ENTITY_HEAD(occupied) = PRIM_END;
                ENTITY_OCCUPIED_SLOT(slot) = TOTAL_VOXELS;
            }
        }
        resetEntityOccupancy(slot);
        #ifdef ENTITY_REFLECTION_HISTORY
            clearFramePoses(slot, frameCounter);
        #endif
    #endif
    // 100% uniform across the entire 8x8x8 workgroup (half of a 16x16x16 super-brick)!
    if (texelFetch(superOccTex, v >> 4, 0).r == 0u) return;
    // 4x4x4 brick early-out before any uncached voxelGridImg load.
    if (texelFetch(brickOccTex, v >> 2, 0).r == 0u) return;

    if (cellHasTerrain(imageLoad(voxelGridImg, v).r)) {
        imageStore(voxelGridImg, v, uvec4(0u));
        resetSurface(slot);
    }
}
