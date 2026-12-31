#ifndef LIB_SCREEN_CLOUD_GLSL
#define LIB_SCREEN_CLOUD_GLSL

#include "/lib/frame/Projection.glsl"

#include "/lib/environment/ScreenCloudTiles.glsl"

#if CLOUD_MODE == 1
vec3 screenCloudRay(ivec2 px) {
    vec2 uv = (vec2(px) + 0.5) * texelSize();
    return screenSkyDirection(uv);
}

// X wraps in azimuth. Texel centers at both ends in Y represent the horizon/poles.
vec2 cloudChartPoint(vec3 ray) {
    vec2 uv = cloudDomeDirToUV(ray, cloudDomeIncludesLowerHemisphere());
    return cloudAtlasChart(uv);
}

// Per-pixel source for the screen cloud composite. Clipped clouds are
// integrated and composited during classification, so those pixels request no samples.
const uint cloudNoSample = 0u;
const uint cloudOverGeometry = 1u;
const uint cloudOverSky = 2u;

#endif

// A cloud already carries its own aerial perspective. On a terrain hit,
// keep it separate until the surface's longer air path has been evaluated.
// Only geometry with intervening cloud needs a payload in the left scratch tile.
layout(rgba16f) uniform writeonly image2D scratchImg;

void compositeScreenCloud(ivec2 pixel, vec4 cloud, bool sky) {
    if (cloud.a > 0.9995 && maxOf(cloud.rgb) <= 1e-5) return;
    vec3 lit = imageLoad(colorimg0, pixel).rgb;
    #if defined(AERIAL_PERSPECTIVE) || defined(TERRAIN_FOG)
        if (!sky) {
            imageStore(scratchImg, pixel, cloud);
            imageStore(colorimg0, pixel, vec4(lit, 0.0));
            return;
        }
    #endif
    vec4 result = vec4(max(lit * cloud.a + cloud.rgb, vec3(0.0)), 1.0);
    imageStore(colorimg0, pixel, result);
    if (sky) imageStore(colorimg5, pixel, result);
}

#endif
