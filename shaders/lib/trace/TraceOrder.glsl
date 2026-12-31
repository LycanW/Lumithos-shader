#ifndef LIB_TRACE_ORDER_GLSL
#define LIB_TRACE_ORDER_GLSL

#include "/lib/sampling/BlueNoise.glsl"
#include "/lib/cache/SurfaceCacheStorage.glsl"

// Only full-rate reflection rays follow the blue-noise tile. The
// cosine / guide mixture in D1 is seeded in pixel space instead.
#if defined(TRACK2_RAY_ORDER) && defined(SPECULAR_REFLECTIONS) && !defined(SPECULAR_CHECKERBOARD)
#define ORDER_SPECULAR_RAYS
const uint TRACE_ORDER_TILES = 256u;

#ifdef STAGE_TRACE_ORDER
shared uint rayKeys[64];

void prepareTraceOrder() {
    uint tile = gl_WorkGroupID.x;
    if (tile >= TRACE_ORDER_TILES) return;
    uint lane = gl_LocalInvocationIndex;
    uvec2 origin = uvec2(tile & 15u, (tile >> 4u) & 15u) * 8u;
    ivec2 pixel = ivec2(origin + uvec2(lane & 7u, lane >> 3u));
    vec2 u = sampleBlueNoiseRG(pixel, frameCounter);
    // Group by azimuth, then radius. The lane makes every rank unique,
    // including duplicate noise values and pixels outside a partial tile.
    uvec2 polar = uvec2(u.yx * 256.0);
    uint key = (((polar.x & 224u) | (polar.y >> 3u)) << 6u) | lane;
    rayKeys[lane] = key;
    barrier();
    uint rank = 0u;
    for (int i = 0; i < 64; ++i) rank += uint(rayKeys[i] < key);
    SC_TRACE_ORDER(tile * 64u + rank) = lane;
}
#else
ivec2 orderedTracePixel() {
    uint tile = (gl_WorkGroupID.x & 15u) + ((gl_WorkGroupID.y & 15u) << 4u);
    uint lane = SC_TRACE_ORDER(tile * 64u + gl_LocalInvocationIndex);
    return ivec2(gl_WorkGroupID.xy * 8u + uvec2(lane & 7u, lane >> 3u));
}
#endif
#endif

#endif
