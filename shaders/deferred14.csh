#version 430 compatibility

#include "/lib/Clouds.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
layout(rgba16f) uniform image2D colorimg0;
layout(rgba16f) uniform writeonly image2D colorimg5;

#if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
#include "/lib/ScreenCloud.glsl"
layout(rgba16f) uniform writeonly image2D scratchImg;
shared uvec2 requests[64];

bool cloudHistoryOffset(uint page, vec2 local, vec2 chart, vec3 ray, int last, out vec2 offset) {
    offset = vec2(0.0);
    NubisViewFrame source = nubisFrames[last % cloudFrames];
    vec3 move = vec3(cameraPositionInt - source.cameraDay.xyz) + cameraPositionFract - source.fractionTime.xyz;
    move.xz -= nubisWindVelocity * (0.05 * float(nubisElapsedTicks(source)));
    if (all(equal(move, vec3(0.0)))) return true;
    ivec2 p = ivec2(floor(local));
    // Opacity-weighted depth follows the visible surface across an empty/opaque edge.
    vec2 f = fract(local);
    vec2 moments = mix(mix(cloudOpacityDepth(page, p), cloudOpacityDepth(page, p + ivec2(1, 0)), f.x),
                       mix(cloudOpacityDepth(page, p + ivec2(0, 1)), cloudOpacityDepth(page, p + 1), f.x), f.y);
    float distance;
    if (moments.x > 0.0) distance = moments.y / moments.x;
    else {
        vec2 first, second;
        nubisViewSpans(nubisCamera(), ray, nubisTraceDistance, first, second);
        vec2 span = first.y > first.x ? first : second;
        if (span.y <= span.x) return true;
        distance = 0.5 * (span.x + span.y);
    }
    // The recorded sample lies on a sphere at the measured distance about the old eye.
    float along = dot(move, ray);
    float disc = distance * distance - dot(move - ray * along, move - ray * along);
    if (disc <= 0.0) return false;
    float t = sqrt(disc) - along;
    if (t <= 0.0) return false;
    offset = cloudChartPoint(normalize(t * ray + move)) - chart;
    offset.x -= round(offset.x / float(cloudChartSize.x)) * float(cloudChartSize.x);
    vec2 projected = local + offset;
    return all(greaterThanEqual(projected, vec2(0.0))) && all(lessThan(projected, vec2(cloudStoredSide - 1)));
}

uint classifyScreenCloud(ivec2 px, vec3 ray) {
    float depth = texelFetch(depthtex1, px, 0).r;
    if (depth >= 0.999999) return cloudOverSky;
    uint flags = texelFetch(colortex1, px, 0).g;
    if (isEyeInWater == 1 || ((flags >> 24u) & 1u) != 0u) return cloudNoSample;

    vec2 uv = (vec2(px) + 0.5) * texelSize();
    vec3 view = screenToView(vec3(uv, depth));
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
    if (all(equal(px, ivec2(0)))) cloudTiles.command = uvec4(cloudStoredSide * cloudStoredSide, 0, 1, 0);
    uvec2 request = uvec2(0u);
    if (all(lessThan(px, res))) {
        vec3 ray = screenCloudRay(px);
        uint route = classifyScreenCloud(px, ray);
        vec2 offset = vec2(0.0);
        if (route != cloudNoSample) {
            if (ray.y > 0.0 || cloudDomeIncludesLowerHemisphere()) {
                vec2 local, chart = cloudChartPoint(ray);
                uint page = cloudPage(chart, local);
                int last = int(cloudTiles.words[cloudCaptureSlot(page)]) - 1;
                bool valid = last >= nubisFrames[frameCounter % cloudFrames].viewport.w && last < frameCounter && frameCounter - last <= cloudUpdatePeriod;
                if (valid) valid = cloudHistoryOffset(page, local, chart, ray, last, offset);
                request = uvec2(page, valid ? 1u : 2u);
            } else route = cloudNoSample;
        }
        imageStore(scratchImg, px + ivec2(res.x, 0), vec4(float(route), offset, 0.0));
    }
    requests[lane] = request;
    barrier();
    if (request.y == 0u) return;
    if (gl_LocalInvocationID.x > 0u && all(equal(request, requests[lane - 1u]))) return;
    if (gl_LocalInvocationID.y > 0u && all(equal(request, requests[lane - 8u]))) return;
    atomicMax(cloudTiles.words[request.x], request.y);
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
