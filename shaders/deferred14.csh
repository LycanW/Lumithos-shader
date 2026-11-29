#version 430 compatibility

#include "/lib/Clouds.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
#if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1
const vec2 workGroupsRender = vec2(0.5, 0.5);
layout(rgba16f) uniform writeonly image2D scratchImg;
#else
const vec2 workGroupsRender = vec2(1.0, 1.0);
layout(rgba16f) uniform image2D colorimg0;
layout(rgba16f) uniform writeonly image2D colorimg5;
#endif

void main() {
    #if !defined(VOLUMETRIC_CLOUDS) || DEBUG_VIEW != 0
        return;
    #elif CLOUD_MODE == 1
    ivec2 px = ivec2(gl_GlobalInvocationID.xy);
    ivec2 size = (ivec2(screenSize()) + 1) / 2;
    if (any(greaterThanEqual(px, size))) return;

    vec2 center = min(vec2(px * 2 + 1), screenSize() - 0.5);
    vec3 ray = normalize(mat3(gbufferModelViewInverse) * screenToView(vec3(center * texelSize(), 1.0)));
    vec3 origin = nubisCamera();
    vec2 first, second;
    nubisViewSpans(origin, ray, nubisTraceDistance, first, second);
    vec4 cloud = nubisTraceSpans(origin, ray, first, second, nubisViewSteps, nubisJitter(px));
    imageStore(scratchImg, px, cloud);
    #else
    ivec2 px = ivec2(gl_GlobalInvocationID.xy);
    ivec2 res = ivec2(screenSize());
    if (any(greaterThanEqual(px, res))) return;

    float depth = texelFetch(depthtex1, px, 0).r;
    bool isSky = (depth >= 0.999999);
    if (!isSky && isEyeInWater == 1) return;

    vec2 uv = (vec2(px) + 0.5) * texelSize();
    float sceneDist = 1e6;
    vec3 rayDir;

    if (isSky) {
        rayDir = normalize(mat3(gbufferModelViewInverse) * screenToView(vec3(uv, 1.0)));
    } else {
        uint w1 = texelFetch(colortex1, px, 0).g;
        if (((w1 >> 24u) & 1u) != 0u) return; // skip first-person hand
        vec3 vp = screenToView(vec3(uv, depth));
        vec3 worldVec = mat3(gbufferModelViewInverse) * vp;
        sceneDist = length(worldVec);
        // Fast early-out for close terrain strictly below cloud base.
        float baseY = cloudBaseAltitude();
        if (cameraPosition.y < baseY - 2.0 && sceneDist < (baseY - cameraPosition.y) - 2.0) {
            return;
        }
        rayDir = worldVec / max(sceneDist, 1e-4);
    }

    vec4 cloud = traceClouds(rayDir, sceneDist, 52);
    if (cloud.a > 0.9995 && maxOf(cloud.rgb) <= 1e-5) return;

    vec3 lit = imageLoad(colorimg0, px).rgb;
    vec3 outCol = max(lit * cloud.a + cloud.rgb, vec3(0.0));
    imageStore(colorimg0, px, vec4(outCol, 1.0));
    if (isSky) {
        imageStore(colorimg5, px, vec4(outCol, 1.0));
    }
    #endif
}
