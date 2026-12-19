#define SCREEN_CLOUD_TILES_WRITE
#include "/fx/lib/Clouds.glsl"
#include "/fx/lib/ScreenCloudTiles.glsl"
layout(local_size_x = 8, local_size_y = 8) in;
#if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
#define NUBIS_CONTINUOUS_TRANSPORT
#include "/fx/lib/NubisGroup.glsl"
#undef NUBIS_CONTINUOUS_TRANSPORT

#ifdef CLOUD_CONTINUOUS_PARTIAL
ivec2 cloudRefreshLocal(uvec2 tile, uint phase, uint quadrant) {
    // One site per 8x8 quadrant. Odd multipliers and xor-shift are bijective on
    // six bits: every quadrant visits all 64 sites once, with page-specific phases.
    uint rank = (39u * phase + 13u * tile.x + 29u * tile.y + 17u * quadrant) & 63u;
    rank = (29u * (rank ^ (rank >> 3u))) & 63u;
    return ivec2(rank & 7u, rank >> 3u) + 8 * ivec2(quadrant & 1u, quadrant >> 1u);
}
#endif
#endif

void main() {
    #if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
    #ifdef CLOUD_CONTINUOUS_PARTIAL
    uvec4 command = cloudTiles.partialCommand;
    const uint width = cloudPartialSites;
    #else
    uvec4 command = cloudTiles.fullCommand;
    const uint width = cloudSitesPerPage;
    #endif
    uint now = cloudFrameStamp();
    uint row = gl_WorkGroupID.y, site = gl_WorkGroupID.x;
    // A malformed row must not change residency or leave partially updated data.
    if (command.w != now || cloudCutStamp() > now || command.y > cloudPageCount || row >= command.y ||
        gl_NumWorkGroups != uvec3(width, command.y, 1u)) return;

    #ifdef CLOUD_CONTINUOUS_PARTIAL
    uint job = cloudTiles.words[cloudPartialSlot(row)];
    uint page = job % cloudPageCount, phase = job / cloudPageCount;
    if (phase >= uint(cloudUpdatePeriod)) return;
    #else
    uint page = cloudTiles.words[cloudFullSlot(row)];
    if (page >= cloudPageCount) return;
    #endif
    uvec2 tile = uvec2(page % uint(cloudPageGrid.x), page / uint(cloudPageGrid.x));
    #ifdef CLOUD_CONTINUOUS_PARTIAL
    ivec2 local = cloudRefreshLocal(tile, phase, site);
    #else
    ivec2 local = ivec2(site % uint(cloudPageSide), site / uint(cloudPageSide));
    #endif
    ivec2 p = cloudPageSide * ivec2(tile) + local;
    vec2 uv = (vec2(p) + vec2(0.5, 0.0)) / vec2(cloudChartSize.x, cloudChartSize.y - 1);
    vec3 ray = cloudDomeUVToDir(uv);
    float distance;
    vec4 cloud = nubisGroupTrace(ray, nubisViewSteps, stbn2D(p, 0, 3u).x, distance);
    if (gl_LocalInvocationIndex == 0u) {
        uint slot = cloudSiteSlot(p);
        cloudTiles.words[slot] = packHalf2x16(cloud.rg);
        cloudTiles.words[slot + 1u] = packHalf2x16(cloud.ba);
        cloudTiles.words[slot + 2u] = floatBitsToUint(distance);
        cloudTiles.words[slot + 3u] = now;
        // Only consumed after the dispatch barrier, by which time every site's
        // group in the row has finished, including on the first frame of a cut.
        if (site == width - 1u) {
            #ifdef CLOUD_CONTINUOUS_PARTIAL
            cloudTiles.words[cloudCursorSlot(page)] = (phase + 1u) % uint(cloudUpdatePeriod);
            #else
            cloudTiles.words[cloudCursorSlot(page)] = 0u;
            #endif
            cloudTiles.words[cloudResidentSlot(page)] = now;
        }
    }
    #endif
}
