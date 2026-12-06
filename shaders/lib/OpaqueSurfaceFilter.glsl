#ifndef LIB_OPAQUE_SURFACE_FILTER_GLSL
#define LIB_OPAQUE_SURFACE_FILTER_GLSL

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
        if (other.w <= 0.0 || abs(other.w - hitGuide.w) > tolerance) continue;
        if (dot(hitNormal, unpackNormal16(uint(other.x))) < 0.9) continue;
        if (limitEmission && texelFetch(colortex5, q, 0).a > 0.0) continue;
        vec2 w = mix(1.0 - f, f, vec2(corner));
        color += w.x * w.y * (opaqueRadianceTexel(q) - center);
    }
    return max(color, vec3(0.0));
}
#endif
