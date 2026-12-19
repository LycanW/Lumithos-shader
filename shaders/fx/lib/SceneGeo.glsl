#ifndef LIB_SCENE_GEO_GLSL
#define LIB_SCENE_GEO_GLSL

#include "/lib/Resources.glsl"

ivec2 sceneAtlasSize() {
    return max(textureSize(colortex14, 0), ivec2(1));
}

vec4 fetchSceneSpecular(vec2 uv, ivec2 specSize) {
    ivec2 px = clamp(ivec2(uv * vec2(specSize)), ivec2(0), specSize - 1);
    return texelFetch(colortex15, px, 0);
}

vec3 faceIndexToNormal(uint faceIdx) {
    const vec3 cubeFaceNormals[6] = vec3[6](
        vec3( 1.0,  0.0,  0.0),
        vec3(-1.0,  0.0,  0.0),
        vec3( 0.0,  1.0,  0.0),
        vec3( 0.0, -1.0,  0.0),
        vec3( 0.0,  0.0,  1.0),
        vec3( 0.0,  0.0, -1.0)
    );
    return cubeFaceNormals[faceIdx];
}

void faceBasis(uint faceIdx, out vec3 tangent, out vec3 bitangent) {
    const vec3 T[6] = vec3[6](
        vec3( 0.0,  0.0, -1.0), // +X
        vec3( 0.0,  0.0,  1.0), // -X
        vec3( 1.0,  0.0,  0.0), // +Y
        vec3( 1.0,  0.0,  0.0), // -Y
        vec3( 1.0,  0.0,  0.0), // +Z
        vec3(-1.0,  0.0,  0.0)  // -Z
    );
    const vec3 B[6] = vec3[6](
        vec3( 0.0, -1.0,  0.0), // +X
        vec3( 0.0, -1.0,  0.0), // -X
        vec3( 0.0,  0.0,  1.0), // +Y
        vec3( 0.0,  0.0, -1.0), // -Y
        vec3( 0.0, -1.0,  0.0), // +Z
        vec3( 0.0, -1.0,  0.0)  // -Z
    );
    tangent = T[faceIdx];
    bitangent = B[faceIdx];
}

// Compute canonical (s, t) in [0, 1]^2 from voxel-local hit point p in [0, 1]^3.
vec2 faceLocalST(uint faceIdx, vec3 p) {
    if (faceIdx == 0u) return vec2(1.0 - p.z, 1.0 - p.y); // +X
    if (faceIdx == 1u) return vec2(      p.z, 1.0 - p.y); // -X
    if (faceIdx == 2u) return vec2(      p.x,       p.z); // +Y
    if (faceIdx == 3u) return vec2(      p.x, 1.0 - p.z); // -Y
    if (faceIdx == 4u) return vec2(      p.x, 1.0 - p.y); // +Z
    return                    vec2(1.0 - p.x, 1.0 - p.y); // -Z
}

// Decode Track 1 face descriptor into exact atlas UV + material metadata.
vec2 decodeFaceAtlasUV(uint desc, uint faceIdx, vec3 localPos, vec2 invAtlasSize, out bool isTinted, out bool isTranslucent, out float emissive) {
    uint uvXform = faceUVTransform(desc);
    decodeFaceMaterial(desc, isTinted, isTranslucent, emissive);

    vec2 st = saturate(faceLocalST(faceIdx, localPos));
    bool swapUV = (uvXform & 4u) != 0u;
    bool flipU  = (uvXform & 2u) != 0u;
    bool flipV  = (uvXform & 1u) != 0u;

    vec2 uv = swapUV ? vec2(st.y, st.x) : st;
    if (flipU) uv.x = 1.0 - uv.x;
    if (flipV) uv.y = 1.0 - uv.y;

    // Slight inset avoids atlas neighbor bleeding at tile borders.
    uv = uv * 0.996 + 0.002;
    vec2 tileOriginUV = vec2(faceTile(desc)) * (1.0 / 512.0);
    vec2 tileExtentUV = vec2(float(faceSizePixels(desc))) * invAtlasSize;
    return tileOriginUV + uv * tileExtentUV;
}

uint packTintAndSky(vec3 tintSrgb, float skyLight) {
    uint rgb = packUnorm4x8(vec4(saturate(tintSrgb), 0.0)) & 0x00ffffffu;
    uint sky4 = uint(round(saturate(skyLight) * 15.0));
    return rgb | (sky4 << 24u);
}

vec3 unpackTint(uint tintAndSky) {
    return unpackUnorm4x8(tintAndSky).rgb;
}

vec3 unpackFaceTint(uint tintAndSky, bool tinted) {
    return tinted ? unpackTint(tintAndSky) : vec3(1.0);
}

float unpackSky(uint tintAndSky) {
    return float((tintAndSky >> 24u) & 15u) * (1.0 / 15.0);
}

// A Track 2 quad keeps the first triangle's origin, side and diagonal.
// traversal.x stores e2.z in its low half. Bit 31 marks a quad and bits
// 16..24 preserve the second triangle's independently rounded origin.
const uint PRIM_QUAD = 0x80000000u;
bool isSceneQuad(uint edgeZ) { return (edgeZ & PRIM_QUAD) != 0u; }

vec3 sceneSnorm(vec3 p) { return roundEven(p * 16383.5); }

ivec2 quadAtlasCoord(vec2 uv) {
    uint word = packUnorm2x16(uv);
    return ivec2(word & 65535u, word >> 16u);
}

uint quadAnchorBits(vec3 origin, vec3 diagonal, vec3 other) {
    vec3 delta = sceneSnorm(other) - sceneSnorm(origin) - sceneSnorm(diagonal);
    uvec3 code = uvec3(delta + 2.0);
    return PRIM_QUAD | (code.x << 16u) | (code.y << 19u) | (code.z << 22u);
}

vec3 quadAnchor(vec3 origin, vec3 diagonal, uint bits) {
    ivec3 delta = ivec3((uvec3(bits) >> uvec3(16, 19, 22)) & 7u) - 2;
    ivec3 c = ivec3(sceneSnorm(origin) + sceneSnorm(diagonal)) + delta;
    return vec3(unpackSnorm2x16((uint(c.x) & 65535u) | (uint(c.y) << 16u)),
                unpackSnorm2x16(uint(c.z)).x) * 2.0;
}

// The diagonal separates the two source triangles at u = 0. Reversing
// both edges leaves the determinant and the face normal unchanged.
bool selectQuadHalf(uint bits, vec3 localOrigin, vec3 p0, inout vec3 e1, inout vec3 e2,
                    vec3 pvec, float invDet, inout vec3 tvec, inout float u) {
    bool reverseHalf = isSceneQuad(bits) && u < 0.0;
    if (reverseHalf) {
        tvec = localOrigin - quadAnchor(p0, e2, bits);
        e1 = -e1;
        e2 = -e2;
        u = dot(tvec, -pvec) * invDet;
    }
    return reverseHalf;
}

vec2 quadCoords(float u, float v, bool reverseHalf) {
    return reverseHalf ? vec2(-u, 1.0 - v) : vec2(u, v);
}

// Pack & unpack Track 2 compact non-cube triangle (48 bytes).
const uint PRIM_EMISSION_SHIFT = 24u;
const uint PRIM_TRANSLUCENT_BIT = 28u;
const uint PRIM_WATER_BIT = 29u;
const uint PRIM_CUTOUT_BIT = 30u;

ScenePrim packScenePrim(vec3 p0, vec3 e1, vec3 e2, vec2 uv0, vec2 uv1, vec2 uv2, vec3 tintSrgb, uint emissive4, bool isTranslucent, bool isWater, uint nextIdx) {
    ScenePrim pr;
    pr.geo.x  = packSnorm2x16(clamp(p0.xy * 0.5, -1.0, 1.0));
    pr.geo.y  = packSnorm2x16(clamp(vec2(p0.z, e1.x) * 0.5, -1.0, 1.0));
    pr.geo.z  = packSnorm2x16(clamp(e1.yz * 0.5, -1.0, 1.0));
    pr.geo.w  = packSnorm2x16(clamp(e2.xy * 0.5, -1.0, 1.0));
    uint packedZ = packSnorm2x16(clamp(vec2(e2.z * 0.5, 0.0), -1.0, 1.0));
    pr.traversal = uvec4(packedZ, nextIdx, nextIdx, 0u);
    uint rgb = packUnorm4x8(vec4(saturate(tintSrgb), 0.0)) & 0x00ffffffu;
    uint flags = rgb | ((emissive4 & 15u) << PRIM_EMISSION_SHIFT)
                     | (uint(isTranslucent) << PRIM_TRANSLUCENT_BIT) | (uint(isWater) << PRIM_WATER_BIT);
    pr.material = uvec4(packUnorm2x16(saturate(uv0)), packUnorm2x16(saturate(uv1)), packUnorm2x16(saturate(uv2)), flags);
    return pr;
}

// Decode triangle geometry without reading UVs or material flags.
void unpackScenePrimGeo(uvec4 geo, uint packedEdgeZ, out vec3 p0, out vec3 e1, out vec3 e2) {

    vec2 g0 = unpackSnorm2x16(geo.x) * 2.0;
    vec2 g1 = unpackSnorm2x16(geo.y) * 2.0;
    vec2 g2 = unpackSnorm2x16(geo.z) * 2.0;
    vec2 g3 = unpackSnorm2x16(geo.w) * 2.0;
    vec2 g4 = unpackSnorm2x16(packedEdgeZ)   * 2.0;

    p0 = vec3(g0.x, g0.y, g1.x);
    e1 = vec3(g1.y, g2.x, g2.y);
    e2 = vec3(g3.x, g3.y, g4.x);
}

void unpackScenePrimGeo(uint idx, out vec3 p0, out vec3 e1, out vec3 e2, out uint nextIdx) {
    uvec4 geo = PRIM_GEO(idx);
    uvec2 encoded = PRIM_TRAVERSAL(idx).xy;
    nextIdx = encoded.y;
    unpackScenePrimGeo(geo, encoded.x, p0, e1, e2);
}

uint scenePrimEmissionLevel(uint material) { return (material >> PRIM_EMISSION_SHIFT) & 15u; }
float unpackScenePrimEmission(uint material) { return float(scenePrimEmissionLevel(material)) * (1.0 / 15.0); }
bool scenePrimTranslucent(uint material) { return ((material >> PRIM_TRANSLUCENT_BIT) & 1u) != 0u; }
bool scenePrimWater(uint material) { return ((material >> PRIM_WATER_BIT) & 1u) != 0u; }
bool scenePrimHasCutout(uint material) { return ((material >> PRIM_CUTOUT_BIT) & 1u) != 0u; }

void unpackScenePrimUVs(uvec4 material, out vec2 uv0, out vec2 uv1, out vec2 uv2) {
    uv0 = unpackUnorm2x16(material.x);
    uv1 = unpackUnorm2x16(material.y);
    uv2 = unpackUnorm2x16(material.z);
}

vec2 scenePrimHitUV(uvec4 material, float u, float v) {
    vec2 uv0, uv1, uv2;
    unpackScenePrimUVs(material, uv0, uv1, uv2);
    return uv0 * (1.0 - u - v) + uv1 * u + uv2 * v;
}

void unpackScenePrim(ScenePrim pr, out vec3 p0, out vec3 e1, out vec3 e2, out vec2 uv0, out vec2 uv1, out vec2 uv2, out vec3 tintSrgb, out float emissive, out bool isTranslucent, out uint nextIdx) {
    unpackScenePrimGeo(pr.geo, pr.traversal.x, p0, e1, e2);
    unpackScenePrimUVs(pr.material, uv0, uv1, uv2);
    nextIdx       = pr.traversal.y;
    tintSrgb      = unpackUnorm4x8(pr.material.w).rgb;
    emissive      = unpackScenePrimEmission(pr.material.w);
    isTranslucent = scenePrimTranslucent(pr.material.w);
}

uvec4 readScenePrimMaterial(uint primitive) {
    return PRIM_MATERIAL(primitive);
}

#ifdef ENTITY_REFLECTIONS_ENABLED
uint readScenePrimTexturePatch(uint primitive) {
    return PRIM_TRAVERSAL(primitive).w;
}
#endif

#ifdef ENTITY_REFLECTION_HISTORY
uint readScenePrimPose(uint primitive) {
    return PRIM_TRAVERSAL(primitive).z;
}
#endif

#endif
