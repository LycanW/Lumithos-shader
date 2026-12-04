#version 430 compatibility

#include "/lib/Clouds.glsl"

layout(local_size_x = 8, local_size_y = 8) in;

#if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
uniform sampler2D scratchTex;
layout(rgba16f) uniform image2D colorimg0;
layout(rgba16f) uniform writeonly image2D colorimg5;
#include "/lib/ScreenCloud.glsl"

vec4 sampleCloudRadiance(ivec2 px, vec2 offset) {
    vec2 local;
    uint page = cloudPage(cloudChartPoint(screenCloudRay(px)), local);
    if (cloudTiles.words[cloudCaptureSlot(page)] != uint(frameCounter) + 1u) local += offset;
    // The offset is carried in an FP16 target; a rounded edge still belongs to this page.
    local = clamp(local, vec2(0.0), vec2(cloudStoredSide - 1));
    ivec2 p = ivec2(local), next = min(p + 1, ivec2(cloudStoredSide - 1));
    vec2 f = fract(local);
    vec4 a = mix(cloudFieldFetch(page, p), cloudFieldFetch(page, ivec2(next.x, p.y)), f.x);
    vec4 b = mix(cloudFieldFetch(page, ivec2(p.x, next.y)), cloudFieldFetch(page, next), f.x);
    return mix(a, b, f.y);
}
#endif

void main() {
    #if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
    ivec2 px = ivec2(gl_GlobalInvocationID.xy);
    ivec2 res = ivec2(screenSize());
    if (any(greaterThanEqual(px, res))) return;

    vec3 request = texelFetch(scratchTex, px + ivec2(res.x, 0), 0).rgb;
    uint route = uint(request.x);
    if (route == cloudNoSample) return;
    compositeScreenCloud(px, sampleCloudRadiance(px, request.yz), route == cloudOverSky);
    #endif
}
