#version 430 compatibility

#include "/lib/Clouds.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
const vec2 workGroupsRender = vec2(1.0, 1.0);

#if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
uniform sampler2D scratchTex;
layout(rgba16f) uniform image2D colorimg0;
layout(rgba16f) uniform writeonly image2D colorimg5;

vec4 sampleCloudRadiance(ivec2 px, ivec2 res) {
    ivec2 limit = (res + 1) / 2 - 1;
    vec2 grid = clamp((vec2(px) - 0.5) * 0.5, vec2(0.0), vec2(limit));
    ivec2 p0 = ivec2(grid);
    ivec2 p1 = min(p0 + 1, limit);
    vec2 f = fract(grid);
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

    float depth = texelFetch(depthtex1, px, 0).r;
    bool sky = depth >= 0.999999;
    if (!sky) {
        uint flags = texelFetch(colortex1, px, 0).g;
        if (isEyeInWater == 1 || ((flags >> 24u) & 1u) != 0u) return;
    }

    vec2 uv = (vec2(px) + 0.5) * texelSize();
    vec3 view = screenToView(vec3(uv, depth));
    float distance = length(view);
    vec3 ray = mat3(gbufferModelViewInverse) * (view / max(distance, 1e-5));
    vec3 origin = nubisCamera();
    vec4 cloud = sampleCloudRadiance(px, res);
    if (!sky) {
        vec3 endpoint = origin + ray * distance;
        if (max(nubisAltitude(origin), nubisAltitude(endpoint)) <= nubisBaseHeight) return;

        vec2 first, second;
        nubisViewSpans(origin, ray, nubisTraceDistance, first, second);
        if (max(first.y, second.y) > distance) {
            // Geometry stops cloud integration at its own depth.
            cloud = nubisTraceSpans(origin, ray, min(first, vec2(distance)), min(second, vec2(distance)),
                                    nubisViewSteps, nubisJitter(px / 2));
        }
    }
    if (cloud.a > 0.9995 && maxOf(cloud.rgb) <= 1e-5) return;

    vec3 lit = imageLoad(colorimg0, px).rgb;
    vec4 result = vec4(max(lit * cloud.a + cloud.rgb, vec3(0.0)), 1.0);
    imageStore(colorimg0, px, result);
    if (sky) imageStore(colorimg5, px, result);
    #endif
}
