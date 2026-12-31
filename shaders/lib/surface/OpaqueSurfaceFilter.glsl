#ifndef LIB_OPAQUE_SURFACE_FILTER_GLSL
#define LIB_OPAQUE_SURFACE_FILTER_GLSL

#include "/lib/history/GuideLayout.glsl"
#include "/lib/frame/Projection.glsl"

#include "/lib/core/Bilinear.glsl"
#include "/lib/trace/ScreenReflectionTrace.glsl"

// The caller supplies the opaque radiance texel from its current pass. Reject
// taps on the sky, hand, or a different face before filtering a bent ray's hit.
vec3 filteredOpaqueSurface(ivec2 px, vec2 pixelPos, vec4 hitGuide, float tolerance, ivec2 guideOffset, ivec2 lastPx, bool limitEmission) {
    vec2 offset = clamp(pixelPos - (vec2(px) + 0.5), vec2(-0.5), vec2(0.5));
    ivec2 side = ivec2(sign(offset));
    vec2 f = abs(offset);
    vec3 hitNormal = lumiUnpackNormal16(uint(hitGuide.x));
    vec3 center = opaqueRadianceTexel(px);
    vec3 color = center;
    for (int i = 1; i < 4; ++i) {
        ivec2 corner = bilinearCorner(i);
        ivec2 q = clamp(px + corner * side, ivec2(0), lastPx);
        vec4 other = texelFetch(prevGuideTex, q + guideOffset, 0);
        if (!screenDepthMatches(other.w, abs(other.w - hitGuide.w), tolerance)) continue;
        if (!screenNormalMatches(dot(hitNormal, lumiUnpackNormal16(uint(other.x))), 0.9)) continue;
        if (limitEmission && texelFetch(colortex5, q, 0).a > 0.0) continue;
        color += bilinearTapWeight(f, corner) * (opaqueRadianceTexel(q) - center);
    }
    return max(color, vec3(0.0));
}

float sampleScreenReflection(ScreenReflectionHit hit, vec3 viewPos, vec3 viewR, bool voxelFallback,
                             bool limitEmission, out vec3 color) {
    color = vec3(0.0);
    if (hit.error >= 1.0) return 0.0;
    if (limitEmission && texelFetch(colortex5, hit.pixel, 0).a > 0.0) return 0.0;

    vec2 res = screenSize();
    ivec2 guideOffset = prevGuideOffset(frameCounter);
    vec4 guide = texelFetch(prevGuideTex, hit.pixel + guideOffset, 0);
    vec3 point = viewPos + viewR * hit.distance;
    vec2 uv = viewToScreen(point).xy;
    vec2 edge = min(uv, 1.0 - uv);
    float confidence = smoothstep(0.0, 0.025, minOf(edge)) *
                       (1.0 - smoothstep(0.65, 1.0, hit.error));
    if (voxelFallback) {
        // Retain sharp voxel lighting where an oblique raster sample would stretch.
        vec3 offset = abs(worldToVoxelPos(viewToWorld(point)) - VOXEL_GRID_CENTER);
        float coverageXZ = 1.0 - smoothstep(VOXEL_GRID_CENTER.x - 10.0,
                                           VOXEL_GRID_CENTER.x - 2.0, max(offset.x, offset.z));
        float coverageY = 1.0 - smoothstep(VOXEL_GRID_CENTER.y - 8.0,
                                          VOXEL_GRID_CENTER.y - 2.0, offset.y);
        float coverage = coverageXZ * coverageY;
        if (coverage > 0.0) {
            vec3 normal = screenGuideViewNormal(guide.x, point);
            float eyeFacing = abs(dot(normal, normalize(point)));
            float rayFacing = max(-dot(normal, viewR), 0.0);
            float stretch = (length(point) * rayFacing) /
                            max((length(viewPos) + hit.distance) * max(eyeFacing, 1e-4), 1e-4);
            float grazingOk = smoothstep(0.22, 0.42, eyeFacing);
            float stretchOk = 1.0 - smoothstep(1.10, 1.75, stretch);
            confidence *= mix(1.0, grazingOk * stretchOk, coverage);
        }
    }
    if (confidence <= 1e-4) return 0.0;

    color = filteredOpaqueSurface(hit.pixel, uv * res, guide, hit.thickness, guideOffset, ivec2(res) - 1, limitEmission);
    if (any(isnan(color)) || any(isinf(color))) {
        color = vec3(0.0);
        return 0.0;
    }
    return confidence;
}
#endif
