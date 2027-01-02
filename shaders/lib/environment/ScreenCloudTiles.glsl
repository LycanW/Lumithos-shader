#ifndef LIB_SCREEN_CLOUD_TILES_GLSL
#define LIB_SCREEN_CLOUD_TILES_GLSL
#if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
#include "/lib/environment/NubisDomain.glsl"

const ivec2 cloudChartSize = ivec2(1536, 512);
const int cloudPageSide = 16;
const ivec2 cloudPageGrid = cloudChartSize / cloudPageSide;
const uint cloudPageCount = uint(cloudPageGrid.x * cloudPageGrid.y);
const uint cloudSitesPerPage = uint(cloudPageSide * cloudPageSide);
const uint cloudPartialSites = cloudSitesPerPage / uint(cloudUpdatePeriod);
const uint cloudNoPage = cloudPageCount;

#if defined(SCREEN_CLOUD_TILES_WRITE) || defined(STAGE_OPAQUE_SPECULAR)
layout(std430, binding = 6) buffer ScreenCloudTiles {
#else
layout(std430, binding = 6) readonly buffer ScreenCloudTiles {
#endif
    uint frameStamp; // frame+1 of the current demand pass
    uint fullCount;
    uint partialCount;
    // Five 3072-word arrays: demand, last completed work, cursor, full queue,
    // partial queue. Then 1536*512 sites of FP16 sun/moon/ambient/T, two FP16 distances in 2 m units, frame+1.
    // The first site is 16-byte aligned. 16 + 4*(5*3072 + 4*1536*512) = 12,644,368 B.
    uint words[5u * cloudPageCount];
    uvec4 sites[];
} cloudTiles;

uint cloudResidentSlot(uint page) { return cloudPageCount + page; }
uint cloudCursorSlot(uint page) { return 2u * cloudPageCount + page; }
uint cloudFullSlot(uint job) { return 3u * cloudPageCount + job; }
uint cloudPartialSlot(uint job) { return 4u * cloudPageCount + job; }
uint cloudSiteSlot(ivec2 p) {
    return uint(p.x + cloudChartSize.x * p.y);
}

uint cloudFrameStamp() { return uint(frameCounter) + 1u; }
uint cloudCutStamp() {
    ivec2 state = nubisFrames[frameCounter % cloudFrames].viewport.zw;
    return state.x == frameCounter ? uint(max(state.y, 0)) + 1u : cloudFrameStamp() + 1u;
}
bool cloudStampValid(uint stamp, uint cut, uint now) {
    return stamp >= cut && stamp <= now;
}
bool cloudPageReady(uint page, uint cut, uint now) {
    return cloudStampValid(cloudTiles.words[cloudResidentSlot(page)], cut, now);
}

vec2 cloudAtlasChart(vec2 uv) {
    return vec2(fract(uv.x) * float(cloudChartSize.x) - 0.5,
                clamp(uv.y, 0.0, 1.0) * float(cloudChartSize.y - 1));
}
void cloudAtlasTaps(vec2 chart, out ivec2 lo, out ivec2 hi, out vec2 f) {
    lo = ivec2(floor(chart));
    f = fract(chart);
    // Don't demand or sample any extra page for a tap with exactly zero weight.
    hi = lo + ivec2(greaterThan(f, vec2(0.0)));
    lo.x = (lo.x + cloudChartSize.x) % cloudChartSize.x;
    hi.x = (hi.x + cloudChartSize.x) % cloudChartSize.x;
}
uvec4 cloudAtlasPages(ivec2 lo, ivec2 hi) {
    ivec2 a = lo / cloudPageSide, b = hi / cloudPageSide;
    return uvec4(a.x + a.y * cloudPageGrid.x, b.x + a.y * cloudPageGrid.x,
                 a.x + b.y * cloudPageGrid.x, b.x + b.y * cloudPageGrid.x);
}

#if defined(SCREEN_CLOUD_TILES_WRITE) || defined(STAGE_OPAQUE_SPECULAR)
uvec4 cloudDistinctPages(uvec4 pages) {
    bool acrossX = pages.y != pages.x;
    bool acrossY = pages.z != pages.x;
    return uvec4(pages.x, acrossX ? pages.y : cloudNoPage, acrossY ? pages.z : cloudNoPage,
                 acrossX && acrossY ? pages.w : cloudNoPage);
}

void requestCloudPage(uint page) {
    atomicOr(cloudTiles.words[page], 1u);
}
#endif

#if !defined(SCREEN_CLOUD_TILES_WRITE) && !defined(NUBIS_WRITE_DOMAIN) && !defined(STAGE_NUBIS_WEATHER_WRITE) && !defined(STAGE_CLOUD_SKY_WRITE) && !defined(STAGE_CLOUD_NOISE_WRITE)
#include "/lib/environment/Clouds.glsl"

// Return missing weight separately; fully resident footprints never sample the dome.
float cloudAtlasTap(ivec2 p, bool ready, uint cut, uint now, out vec4 data, out vec3 depthMoment) {
    data = vec4(0.0);
    depthMoment = vec3(0.0);
    if (!ready) return 1.0; // Unfilled pages have uninitialized site storage.
    uvec4 site = cloudTiles.sites[cloudSiteSlot(p)];
    uint stamp = site.w;
    if (!cloudStampValid(stamp, cut, now)) return 1.0;
    float missing = smoothstep(float(cloudUpdatePeriod), float(2 * cloudUpdatePeriod), float(now - stamp));
    if (missing < 1.0) {
        vec4 transport = vec4(unpackHalf2x16(site.x), unpackHalf2x16(site.y));
        float available = 1.0 - missing;
        data = available * transport;
        float opacity = 1.0 - transport.a;
        // A faint layer can round T to 1 in FP16 but still carry scattering.
        // Use its ambient weight for depth only, never to change its alpha.
        float w = available * (opacity > 0.0 ? opacity : transport.z);
        depthMoment = w * vec3(1.0, 2.0 * unpackHalf2x16(site.z));
    }
    return missing;
}

vec4 cloudAtlasResolve(vec2 uv, vec3 ray, vec3 airlight) {
    ivec2 lo, hi;
    vec2 f;
    cloudAtlasTaps(cloudAtlasChart(uv), lo, hi, f);
    uvec4 pages = cloudAtlasPages(lo, hi);
    #ifdef STAGE_OPAQUE_SPECULAR
        // D2 reads the previous atlas. Request the exact footprint of
        // this visible sky ray for the update after D14's screen demand.
        uvec4 request = cloudDistinctPages(pages);
        requestCloudPage(request.x);
        if (request.y != cloudNoPage) requestCloudPage(request.y);
        if (request.z != cloudNoPage) requestCloudPage(request.z);
        if (request.w != cloudNoPage) requestCloudPage(request.w);
    #endif
    uint cut = cloudCutStamp(), now = cloudFrameStamp();
    bool ra = cloudPageReady(pages.x, cut, now);
    bool rb = pages.y == pages.x ? ra : cloudPageReady(pages.y, cut, now);
    bool rc = pages.z == pages.x ? ra : cloudPageReady(pages.z, cut, now);
    bool rd = pages.w == pages.z ? rc : (pages.w == pages.y ? rb : cloudPageReady(pages.w, cut, now));
    vec4 a, b, c, d;
    vec3 za, zb, zc, zd;
    float ma = cloudAtlasTap(lo, ra, cut, now, a, za);
    float mb = cloudAtlasTap(ivec2(hi.x, lo.y), rb, cut, now, b, zb);
    float mc = cloudAtlasTap(ivec2(lo.x, hi.y), rc, cut, now, c, zc);
    float md = cloudAtlasTap(hi, rd, cut, now, d, zd);
    vec4 cloud = mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
    float missing = mix(mix(ma, mb, f.x), mix(mc, md, f.x), f.y);
    vec3 depth = mix(mix(za, zb, f.x), mix(zc, zd, f.x), f.y);
    if (depth.x > 0.0) {
        // nubisRadiance is linear in scatter and opacity. They are already
        // weighted by availability, so count missing taps as clear for shading
        // only. Keep cloud.a intact and add the dome in radiance/T space below.
        cloud.rgb = nubisRadiance(nubisCamera(), ray, depth.yz / depth.x,
                                  min(cloud.a + missing, 1.0), cloud.rgb, airlight).rgb;
    } else {
        cloud.rgb = vec3(0.0);
    }
    if (missing > 0.0) cloud += missing * sampleCloudDome(uv);
    return cloud;
}
#endif
#endif
#endif
