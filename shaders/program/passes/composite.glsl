layout(local_size_x = 8, local_size_y = 8) in;
#include "/lib/SurfaceCachePublish.glsl"
#include "/lib/LumistralFrameUpdate.glsl"

#if DEBUG_VIEW == 5 || DEBUG_VIEW == 6
    #define LUMI_FSR_PREPARE_DEBUG_OUTPUT
#endif
#include "/fx/program/passes/PrepareFsrInputs.glsl"

void main() {
    uint lanes = gl_NumWorkGroups.x * gl_NumWorkGroups.y * gl_WorkGroupSize.x * gl_WorkGroupSize.y;
    for (uint slot = scInvocationIndex(); slot < SC_TOTAL_SLOTS; slot += lanes) scResolveRequest(slot);

    // Luminolith per-frame SHaRC sparse update.
    ivec2 res = ivec2(screenSize());
    ivec2 tileCount = (res + int(SHARC_TILE_SIZE) - 1) / int(SHARC_TILE_SIZE);
    uint tileTotal = uint(tileCount.x) * uint(tileCount.y);
    uint fthread = uint(gl_GlobalInvocationID.y) * uint(res.x) + uint(gl_GlobalInvocationID.x);
    if (fthread < tileTotal) {
        ivec2 tile = ivec2(int(fthread % uint(tileCount.x)), int(fthread / uint(tileCount.x)));
        uint tileId = uint(tile.x + tile.y * tileCount.x);
        if ((tileId % LUM_SHARC_UPDATE_STRIDE) == (uint(frameCounter) % LUM_SHARC_UPDATE_STRIDE))
            lumSharcUpdateTile(tile, tileCount);
    }

    prepareFsrInputs();
}
