#ifndef LIB_SURFACE_GUIDE_GLSL
#define LIB_SURFACE_GUIDE_GLSL

#include "/lib/frame/Projection.glsl"
#include "/lib/surface/GBuffer.glsl"
#include "/lib/surface/SpecularResponse.glsl"

// Current-frame filtering and next-frame reprojection classify the same lobe.
// Their depths, normal encodings and invalid-pixel sentinels are distinct.
bool filterGloss(float roughness, float f0, bool hand) {
    return hasSpecularTrace(roughness, f0, hand) && !usesMirrorDirection(roughness);
}

// The G-buffer octahedron has integer radius 127. Unfold it once before
// spatial filtering. Its three signed coordinates still fit exactly in
// 24 bits, and the temporary guide stores that integer exactly in FP32.
float filterNormalCode(uint word) {
    vec2 p = vec2(word & 255u, (word >> 8u) & 255u) - 127.0;
    float z = 127.0 - abs(p.x) - abs(p.y);
    p += sign(p) * min(z, 0.0);
    return float(packSnorm4x8(vec4(p, z, 0.0) * (1.0 / 127.0)));
}

vec3 filterNormal(float code) {
    return normalize(unpackSnorm4x8(uint(code)).xyz);
}

vec4 currentFilterGuide(uint normals, float depth, float roughness, float f0, bool hand) {
    float z = hand || depth >= 0.999999 ? 0.0 : linearizeDepth(depth);
    float gloss = filterGloss(roughness, f0, hand) ? roughness : -1.0;
    return vec4(filterNormalCode(normals), filterNormalCode(normals >> 16u), gloss, z);
}

vec4 readCurrentFilterGuide(ivec2 p, out uint normals) {
    float rough, f0;
    bool hand;
    readGBufferSpecMask(p, rough, f0, hand);
    float depth = texelFetch(depthtex1, p, 0).r;
    normals = texelFetch(colortex2, p, 0).r;
    return currentFilterGuide(normals, depth, rough, f0, hand);
}

const uint HISTORY_GLOSS_BIT = 1u << 16u;

bool historyHasGloss(vec4 guide) {
    return (uint(guide.x) & HISTORY_GLOSS_BIT) != 0u;
}

// D13 publishes sky in this frame's guide. The hand also has no reusable
// surface, but must occlude the sky in the later reflection passes.
vec4 skyHistoryGuide() { return vec4(0.0); }
bool historyShowsSky(vec4 guide) { return guide.w == 0.0; }

// Reproject using the actual shaded surface, including distant geometry.
// Sky writes zero in the lighting pass. Negative depth identifies the hand.
vec4 surfaceHistoryGuide(GBufferMat mat, vec3 viewPos) {
    if (mat.isHand) return vec4(0.0, 0.0, 0.0, -1.0);
    uint face = lumiPackNormal16(mat.geoNormal);
    #ifdef SPECULAR_REFLECTIONS
        if (filterGloss(mat.roughness, mat.f0, mat.isHand)) face |= HISTORY_GLOSS_BIT;
    #endif
    return vec4(float(face), float(lumiPackNormal16(mat.shadeNormal)), mat.roughness, -viewPos.z);
}

#endif
