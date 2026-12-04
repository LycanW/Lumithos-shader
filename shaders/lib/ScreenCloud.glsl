#ifndef LIB_SCREEN_CLOUD_GLSL
#define LIB_SCREEN_CLOUD_GLSL

#include "/lib/ScreenCloudTiles.glsl"

vec3 screenCloudRay(ivec2 px) {
    vec2 uv = (vec2(px) + 0.5) * texelSize();
    return normalize(mat3(gbufferModelViewInverse) * screenToView(vec3(uv, 1.0)));
}

// X wraps in azimuth. Texel centers at both ends in Y represent the horizon/poles.
vec2 cloudChartPoint(vec3 ray) {
    vec2 uv = cloudDomeDirToUV(ray, cloudDomeIncludesLowerHemisphere());
    return vec2(fract(uv.x) * float(cloudChartSize.x) - 0.5, uv.y * float(cloudChartSize.y - 1));
}

// Per-pixel source for the screen cloud composite. Clipped clouds are
// integrated and composited during classification, so those pixels request no samples.
const uint cloudNoSample = 0u;
const uint cloudOverGeometry = 1u;
const uint cloudOverSky = 2u;

void compositeScreenCloud(ivec2 pixel, vec4 cloud, bool sky) {
    if (cloud.a > 0.9995 && maxOf(cloud.rgb) <= 1e-5) return;
    vec3 lit = imageLoad(colorimg0, pixel).rgb;
    vec4 result = vec4(max(lit * cloud.a + cloud.rgb, vec3(0.0)), 1.0);
    imageStore(colorimg0, pixel, result);
    if (sky) imageStore(colorimg5, pixel, result);
}

#endif
