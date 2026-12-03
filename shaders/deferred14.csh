#version 430 compatibility

#include "/lib/Clouds.glsl"
#include "/lib/RenderScale.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
WORKGROUPS_RENDER_FULL
layout(rgba16f) uniform image2D colorimg0;
layout(rgba16f) uniform writeonly image2D colorimg5;

#if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
#include "/lib/ScreenCloud.glsl"
#include "/lib/ScreenCloudTiles.glsl"
layout(rgba16f) uniform writeonly image2D scratchImg;

uint classifyScreenCloud(ivec2 px) {
    float depth = texelFetch(depthtex1, px, 0).r;
    if (depth >= 0.999999) return cloudOverSky;
    uint flags = texelFetch(colortex1, px, 0).g;
    if (isEyeInWater == 1 || ((flags >> 24u) & 1u) != 0u) return cloudNoSample;

    vec2 uv = (vec2(px) + 0.5) * texelSize();
    vec3 view = screenToView(vec3(uv, depth));
    float distance = length(view);
    vec3 ray = mat3(gbufferModelViewInverse) * (view / max(distance, 1e-5));
    vec3 origin = nubisCamera();
    if (max(nubisAltitude(origin), nubisAltitude(origin + ray * distance)) <= nubisBaseHeight) {
        return cloudNoSample;
    }

    vec2 first, second;
    nubisViewSpans(origin, ray, nubisTraceDistance, first, second);
    if (max(first.y, second.y) > distance) {
        vec4 cloud = nubisTraceSpans(origin, ray, min(first, vec2(distance)), min(second, vec2(distance)),
                                    nubisViewSteps, nubisJitter(px / 2));
        compositeScreenCloud(px, cloud, false);
        return cloudNoSample;
    }
    return cloudOverGeometry;
}
#endif

void main() {
    #if !defined(VOLUMETRIC_CLOUDS) || DEBUG_VIEW != 0
        return;
    #elif CLOUD_MODE == 1
    ivec2 px = ivec2(gl_GlobalInvocationID.xy);
    ivec2 res = ivec2(screenSize());
    if (any(greaterThanEqual(px, res))) return;
    if (all(equal(px, ivec2(0)))) {
        cloudTiles.groupsX = 0u;
        cloudTiles.groupsY = 0u;
        cloudTiles.groupsZ = 1u;
        cloudTiles.count = 0u;
    }
    imageStore(scratchImg, px + ivec2(res.x, 0), vec4(float(classifyScreenCloud(px))));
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
