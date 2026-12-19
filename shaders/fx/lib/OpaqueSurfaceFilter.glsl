#ifndef LIB_OPAQUE_SURFACE_FILTER_GLSL
#define LIB_OPAQUE_SURFACE_FILTER_GLSL
#include "/fx/lib/ScreenReflectionTrace.glsl"

// The caller supplies the opaque radiance texel from its current pass. Reject
// taps on the sky, hand, or a different face before filtering a bent ray's hit.
vec3 filteredOpaqueSurface(ivec2 px, vec2 pixelPos, vec4 hitGuide, float tolerance, ivec2 guideOffset, ivec2 lastPx, bool limitEmission) {
    vec2 offset = clamp(pixelPos - (vec2(px) + 0.5), vec2(-0.5), vec2(0.5));
    ivec2 side = ivec2(sign(offset));
    vec2 f = abs(offset);
    vec3 hitNormal = unpackNormal16(uint(hitGuide.x));
    vec3 center = opaqueRadianceTexel(px);
    vec3 color = center;
    for (int i = 1; i < 4; ++i) {
        ivec2 corner = ivec2(i & 1, i >> 1);
        ivec2 q = clamp(px + corner * side, ivec2(0), lastPx);
        vec4 other = texelFetch(prevGuideTex, q + guideOffset, 0);
        if (!screenDepthMatches(other.w, abs(other.w - hitGuide.w), tolerance)) continue;
        if (!screenNormalMatches(dot(hitNormal, unpackNormal16(uint(other.x))), 0.9)) continue;
        if (limitEmission && texelFetch(colortex5, q, 0).a > 0.0) continue;
        vec2 w = mix(1.0 - f, f, vec2(corner));
        color += w.x * w.y * (opaqueRadianceTexel(q) - center);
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
    float confidence = smoothstep(0.0, 0.025, min(edge.x, edge.y)) *
                       (1.0 - smoothstep(0.65, 1.0, hit.error));
    if (voxelFallback) {
        // Retain sharp voxel lighting where an oblique raster sample would stretch.
        vec3 offset = abs(worldToVoxelPos(viewToWorld(point)) -
                          vec3(VOXEL_RES_XZ * 0.5, VOXEL_RES_Y * 0.5, VOXEL_RES_XZ * 0.5));
        float coverageXZ = 1.0 - smoothstep(float(VOXEL_RES_XZ) * 0.5 - 10.0,
                                           float(VOXEL_RES_XZ) * 0.5 - 2.0, max(offset.x, offset.z));
        float coverageY = 1.0 - smoothstep(float(VOXEL_RES_Y) * 0.5 - 8.0,
                                          float(VOXEL_RES_Y) * 0.5 - 2.0, offset.y);
        float coverage = coverageXZ * coverageY;
        if (coverage > 0.0) {
            vec3 normal = mat3(gbufferModelView) * unpackNormal16(uint(guide.x) & 65535u);
            if (dot(normal, point) > 0.0) normal = -normal;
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
