#define SCREEN_CLOUD_TILES_WRITE
#include "/program/IrisBindings.glsl"
#include "/lib/sampling/BlueNoise.glsl"
#include "/lib/environment/Clouds.glsl"
#include "/lib/environment/ScreenCloudTiles.glsl"
layout(local_size_x = 8, local_size_y = 8) in;
#if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
// 3072 pages x 4 sites per refresh. Fill requests may need more work:
// stride over the whole queue without a GPU-written indirect command.
const ivec3 workGroups = ivec3(12288, 1, 1);
#define NUBIS_CONTINUOUS_TRANSPORT
#include "/lib/environment/NubisGroup.glsl"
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
    uint now = cloudFrameStamp();
    uint full = cloudTiles.fullCount, partial = cloudTiles.partialCount;
    if (cloudTiles.frameStamp != now || cloudCutStamp() > now || full + partial > cloudPageCount) return;
    uint fullSites = full * cloudSitesPerPage;
    uint total = fullSites + partial * cloudPartialSites;
    for (uint i = gl_WorkGroupID.x; i < total; i += gl_NumWorkGroups.x) {
        bool refresh = i >= fullSites;
        uint page, site, phase = 0u;
        if (refresh) {
            uint index = i - fullSites;
            uint job = cloudTiles.words[cloudPartialSlot(index / cloudPartialSites)];
            page = job % cloudPageCount;
            phase = job / cloudPageCount;
            site = index % cloudPartialSites;
        } else {
            page = cloudTiles.words[cloudFullSlot(i / cloudSitesPerPage)];
            site = i % cloudSitesPerPage;
        }
        uvec2 tile = uvec2(page % uint(cloudPageGrid.x), page / uint(cloudPageGrid.x));
        ivec2 local = refresh ? cloudRefreshLocal(tile, phase, site)
                              : ivec2(site % uint(cloudPageSide), site / uint(cloudPageSide));
        ivec2 p = cloudPageSide * ivec2(tile) + local;
        vec2 uv = (vec2(p) + vec2(0.5, 0.0)) / vec2(cloudChartSize.x, cloudChartSize.y - 1);
        vec3 ray = cloudDomeUVToDir(uv);
        vec2 distances;
        vec4 cloud = nubisGroupTrace(ray, nubisViewSteps, stbn2D(p, 0, 3u).x, distances);
        if (gl_LocalInvocationIndex == 0u) {
            cloudTiles.sites[cloudSiteSlot(p)] = uvec4(packHalf2x16(cloud.rg), packHalf2x16(cloud.ba),
                                                       packHalf2x16(distances * 0.5), now);
            // Publication is consumed after the dispatch barrier.
            if (site + 1u == (refresh ? cloudPartialSites : cloudSitesPerPage)) {
                cloudTiles.words[cloudCursorSlot(page)] = refresh ? (phase + 1u) % uint(cloudUpdatePeriod) : 0u;
                cloudTiles.words[cloudResidentSlot(page)] = now;
            }
        }
    }
    #endif
}
