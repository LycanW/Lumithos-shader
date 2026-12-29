#define SCREEN_CLOUD_TILES_WRITE
#include "/fx/lib/Clouds.glsl"
#include "/fx/lib/ScreenCloudTiles.glsl"
layout(local_size_x = 8, local_size_y = 8) in;
#if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
#define NUBIS_CONTINUOUS_TRANSPORT
#include "/fx/lib/NubisGroup.glsl"
#undef NUBIS_CONTINUOUS_TRANSPORT

ivec2 cloudRefreshLocal(uvec2 tile, uint phase, uint quadrant) {
    // One site per 8x8 quadrant. Odd multipliers and xor-shift are bijective on
    // six bits: every quadrant visits all 64 sites once, with page-specific phases.
    uint rank = (39u * phase + 13u * tile.x + 29u * tile.y + 17u * quadrant) & 63u;
    rank = (29u * (rank ^ (rank >> 3u))) & 63u;
    return ivec2(rank & 7u, rank >> 3u) + 8 * ivec2(quadrant & 1u, quadrant >> 1u);
}
#endif

void main() {
    #if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
    uvec4 command = cloudTiles.command;
    uint now = cloudFrameStamp();
    uint full = cloudTiles.fullCount, partial = cloudTiles.partialCount;
    uint fullRows = full * cloudRowsPerPage;
    uint rows = fullRows + (partial + cloudJobsPerRow - 1u) / cloudJobsPerRow;
    if (command.w != now || cloudCutStamp() > now || full + partial > cloudPageCount ||
        gl_NumWorkGroups != uvec3(cloudRowWidth, rows, 1u)) return;

    uint row = gl_WorkGroupID.y, col = gl_WorkGroupID.x;
    bool refresh = row >= fullRows;
    uint page, site, phase = 0u;
    if (refresh) {
        uint index = (row - fullRows) * cloudJobsPerRow + col / cloudPartialSites;
        if (index >= partial) return; // Padding in the final row, at most twelve groups.
        uint job = cloudTiles.words[cloudPartialSlot(index)];
        page = job % cloudPageCount;
        phase = job / cloudPageCount;
        if (phase >= uint(cloudUpdatePeriod)) return;
        site = col % cloudPartialSites;
    } else {
        page = cloudTiles.words[cloudFullSlot(row / cloudRowsPerPage)];
        if (page >= cloudPageCount) return;
        site = (row % cloudRowsPerPage) * cloudRowWidth + col;
    }
    uvec2 tile = uvec2(page % uint(cloudPageGrid.x), page / uint(cloudPageGrid.x));
    ivec2 local = refresh ? cloudRefreshLocal(tile, phase, site)
                          : ivec2(site % uint(cloudPageSide), site / uint(cloudPageSide));
    ivec2 p = cloudPageSide * ivec2(tile) + local;
    vec2 uv = (vec2(p) + vec2(0.5, 0.0)) / vec2(cloudChartSize.x, cloudChartSize.y - 1);
    vec3 ray = cloudDomeUVToDir(uv);
    float distance;
    vec4 cloud = nubisGroupTrace(ray, nubisViewSteps, stbn2D(p, 0, 3u).x, distance);
    if (gl_LocalInvocationIndex == 0u) {
        cloudTiles.sites[cloudSiteSlot(p)] = uvec4(packHalf2x16(cloud.rg), packHalf2x16(cloud.ba),
                                                   floatBitsToUint(distance), now);
        // Publication is consumed after the dispatch barrier.
        if (site + 1u == (refresh ? cloudPartialSites : cloudSitesPerPage)) {
            cloudTiles.words[cloudCursorSlot(page)] = refresh ? (phase + 1u) % uint(cloudUpdatePeriod) : 0u;
            cloudTiles.words[cloudResidentSlot(page)] = now;
        }
    }
    #endif
}
