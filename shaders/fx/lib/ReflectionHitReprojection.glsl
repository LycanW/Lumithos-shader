#include "/lib/history/GuideLayout.glsl"
#include "/lib/frame/Projection.glsl"

#if defined(SPECULAR_REFLECTIONS) && defined(SPECULAR_SSR) && defined(LIB_VOXEL_GLOBAL_REFLECTION_GLSL)
#include "/lib/core/Bilinear.glsl"
#include "/lib/trace/ScreenReflectionTrace.glsl"
// A projected voxel hit may reuse raster lighting only when the raster depth
// and normal describe that very surface, including at its filtering taps.
bool rasterMatchesReflectionHit(ivec2 px, vec4 guide, TraceHit hit, vec2 res, float voxelId, float tolerance) {
    if (guide.w <= 0.0 || guide.y != voxelId) return false;
    vec3 normal = lumiUnpackNormal16(uint(guide.x) & 65535u);
    if (dot(normal, hit.normal) < 0.9) return false;

    vec3 eyeRay = screenToView(vec3((vec2(px) + 0.5) / res, 0.5));
    vec3 rasterWorld = viewToWorld(screenGuideViewPosition(guide, eyeRay));
    if (abs(screenPlaneOffset(rasterWorld, hit.worldPos, hit.normal)) > tolerance) return false;

    return true;
}

float reprojectReflectionHit(TraceHit hit, vec3 rayDir, out vec3 color) {
    vec3 viewHit = (gbufferModelView * vec4(hit.worldPos, 1.0)).xyz;
    if (-viewHit.z < near) return 0.0;

    vec2 uv = viewToScreen(viewHit).xy;
    vec2 edge = min(uv, 1.0 - uv);
    float weight = smoothstep(0.0, 0.025, minOf(edge));
    if (weight <= 0.0) return 0.0;

    vec3 viewNormal = mat3(gbufferModelView) * hit.normal;
    float facing = -dot(viewNormal, normalize(viewHit));
    float stretching = max(-dot(hit.normal, rayDir), 0.0) / max(facing, 1e-4);
    weight *= smoothstep(0.22, 0.42, facing) * (1.0 - smoothstep(1.10, 1.75, stretching));
    if (weight <= 1e-4) return 0.0;

    vec2 res = screenSize();
    vec2 pixel = uv * res;
    ivec2 px = ivec2(floor(pixel));
    ivec2 guideOffset = prevGuideOffset(frameCounter);
    vec4 guide = texelFetch(prevGuideTex, px + guideOffset, 0);
    float tolerance = clamp(0.008 + 2.0 * -viewHit.z / res.y, 0.01, 0.12);
    float voxelId = float(voxelLinearIndex(hit.voxel) + 1u);
    if (!rasterMatchesReflectionHit(px, guide, hit, res, voxelId, tolerance)) return 0.0;

    vec2 offset = pixel - (vec2(px) + 0.5);
    ivec2 side = ivec2(sign(offset));
    vec2 f = abs(offset);
    vec3 center = opaqueRadianceTexel(px);
    color = center;
    for (int i = 1; i < 4; ++i) {
        ivec2 corner = bilinearCorner(i);
        ivec2 q = clamp(px + corner * side, ivec2(0), ivec2(res) - 1);
        vec4 other = texelFetch(prevGuideTex, q + guideOffset, 0);
        if (!rasterMatchesReflectionHit(q, other, hit, res, voxelId, tolerance)) continue;
        color += bilinearTapWeight(f, corner) * (opaqueRadianceTexel(q) - center);
    }
    color = max(color, vec3(0.0)) * hit.throughput;
    return any(isnan(color)) || any(isinf(color)) ? 0.0 : weight;
}
#endif
