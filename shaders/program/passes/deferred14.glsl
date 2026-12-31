
#include "/program/IrisBindings.glsl"
#include "/lib/surface/ViewDirections.glsl"
#include "/lib/frame/Projection.glsl"
#include "/lib/surface/GBuffer.glsl"
#include "/lib/surface/SpecularResponse.glsl"
#include "/lib/environment/Clouds.glsl"
#include "/lib/compat/DistantDepth.glsl"
#include "/lib/surface/GBufferEncoding.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
layout(rgba16f) uniform image2D colorimg0;
layout(rgba16f) uniform writeonly image2D colorimg5;

#if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
#define SCREEN_CLOUD_TILES_WRITE
#include "/lib/environment/ScreenCloud.glsl"
layout(rgba16f) uniform writeonly image2D scratchImg;
shared uvec4 requests[64];

uvec4 cloudFootprintRequests(vec3 ray) {
    ivec2 lo, hi;
    vec2 f;
    cloudAtlasTaps(cloudChartPoint(ray), lo, hi, f);
    uvec4 pages = cloudAtlasPages(lo, hi);
    bool acrossX = pages.y != pages.x;
    bool acrossY = pages.z != pages.x;
    return uvec4(pages.x, acrossX ? pages.y : cloudNoPage, acrossY ? pages.z : cloudNoPage,
                 acrossX && acrossY ? pages.w : cloudNoPage);
}

uint classifyScreenCloud(ivec2 px, vec3 ray) {
    vec3 view;
    if (!opaqueSceneView(px, view)) return cloudOverSky;
    uint flags = texelFetch(colortex1, px, 0).g;
    if (isEyeInWater == 1 || gBufferIsHand(flags)) return cloudNoSample;

    float distance = length(view);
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
    if (any(greaterThanEqual(ivec2(gl_WorkGroupID.xy) * 8, res))) return;
    uint lane = gl_LocalInvocationIndex;
    if (lane == 0u && all(equal(gl_WorkGroupID, uvec3(0u)))) {
        uint now = cloudFrameStamp();
        cloudTiles.frameStamp = now;
        cloudTiles.fullCount = 0u;
        cloudTiles.partialCount = 0u;
    }
    uvec4 request = uvec4(cloudNoPage);
    if (all(lessThan(px, res))) {
        vec3 ray = screenCloudRay(px);
        uint route = classifyScreenCloud(px, ray);
        if (route != cloudNoSample) {
            if (ray.y > 0.0 || cloudDomeIncludesLowerHemisphere()) {
                request = cloudFootprintRequests(ray);
            } else route = cloudNoSample;
        } else if (isEyeInWater == 0) {
            // Demand-page reflected sky directions for smooth opaque mirrors so mirror sky
            // reflections sample the 1536x512 angular cloud cache instead of the 128x64 dome.
            float roughness, f0Raw;
            bool isHand;
            readGBufferSpecMask(px, roughness, f0Raw, isHand);
            if (!isHand && roughness < 0.25 && hasSpecularTrace(roughness, f0Raw, false)
                    && reflectionSkyVisibility(readGBuffer(px).skyLight) > 0.0) {
                vec3 geoNormal, shadeNormal;
                readGBufferNormals(px, geoNormal, shadeNormal);
                vec3 viewDir = -ray;
                shadeNormal = fixGrazingShadeNormal(shadeNormal, geoNormal, viewDir);
                vec3 reflDir = clampReflectionAboveGeo(reflect(ray, shadeNormal), geoNormal, viewDir);
                if (reflDir.y > 0.0 || cloudDomeIncludesLowerHemisphere()) {
                    request = cloudFootprintRequests(reflDir);
                }
            }
        }
        ivec2 scratchPx = px + ivec2(res.x, 0);
        if (all(lessThan(scratchPx, imageSize(scratchImg)))) {
            imageStore(scratchImg, scratchPx, vec4(float(route), 0.0, 0.0, 0.0));
        }
    }
    requests[lane] = request;
    barrier();
    // The earliest lane mentioning a page always emits it. Test against all
    // taps of left/up neighbors so crossing texel or page edges doesn't spam atomics.
    uvec4 left = gl_LocalInvocationID.x > 0u ? requests[lane - 1u] : uvec4(cloudNoPage);
    uvec4 up = gl_LocalInvocationID.y > 0u ? requests[lane - 8u] : uvec4(cloudNoPage);
    for (int tap = 0; tap < 4; ++tap) {
        uint page = request[tap];
        if (page == cloudNoPage || any(equal(uvec4(page), left)) || any(equal(uvec4(page), up))) continue;
        atomicOr(cloudTiles.words[page], 1u);
    }
    #else
    ivec2 px = ivec2(gl_GlobalInvocationID.xy);
    ivec2 res = ivec2(screenSize());
    if (any(greaterThanEqual(px, res))) return;

    vec3 vp;
    bool isSky = !opaqueSceneView(px, vp);
    if (!isSky && isEyeInWater == 1) return;

    vec2 uv = (vec2(px) + 0.5) * texelSize();
    float sceneDist = 1e6;
    vec3 rayDir;

    if (isSky) {
        rayDir = screenSkyDirection(uv);
    } else {
        uint w1 = texelFetch(colortex1, px, 0).g;
        if (gBufferIsHand(w1)) return; // skip first-person hand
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
