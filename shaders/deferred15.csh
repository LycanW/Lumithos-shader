#version 430 compatibility

#include "/lib/Clouds.glsl"
#include "/lib/RenderScale.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
WORKGROUPS_RENDER_FULL

#if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
uniform sampler2D scratchTex;
layout(rgba16f) uniform image2D colorimg0;
layout(rgba16f) uniform writeonly image2D colorimg5;
#include "/lib/ScreenCloud.glsl"

vec4 sampleCloudRadiance(ivec2 px, ivec2 res) {
    ivec2 limit = (res + 1) / 2 - 1;
    vec2 grid = clamp((vec2(px) - 0.5) * 0.5, vec2(0.0), vec2(limit));
    ivec2 p0 = ivec2(grid);
    vec2 f = fract(grid);
    // Zero-weight taps can point to half-resolution samples that were not dispatched.
    ivec2 p1 = min(p0 + ivec2(greaterThan(f, vec2(0.0))), limit);
    vec4 a = mix(texelFetch(scratchTex, p0, 0), texelFetch(scratchTex, ivec2(p1.x, p0.y), 0), f.x);
    vec4 b = mix(texelFetch(scratchTex, ivec2(p0.x, p1.y), 0), texelFetch(scratchTex, p1, 0), f.x);
    return mix(a, b, f.y);
}
#endif

void main() {
    #if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
    ivec2 px = ivec2(gl_GlobalInvocationID.xy);
    ivec2 res = ivec2(screenSize());
    if (any(greaterThanEqual(px, res))) return;

    uint route = uint(texelFetch(scratchTex, px + ivec2(res.x, 0), 0).r);
    if (route == cloudNoSample) return;
    compositeScreenCloud(px, sampleCloudRadiance(px, res), route == cloudOverSky);
    #endif
}
