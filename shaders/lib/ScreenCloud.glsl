#ifndef LIB_SCREEN_CLOUD_GLSL
#define LIB_SCREEN_CLOUD_GLSL

// Per-pixel source for the half-resolution cloud composite. Clipped clouds are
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
