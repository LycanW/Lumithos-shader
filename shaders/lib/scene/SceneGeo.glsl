#ifndef LIB_SCENE_GEO_GLSL
#define LIB_SCENE_GEO_GLSL


ivec2 sceneAtlasSize() {
    return max(textureSize(lumiBlockAtlas, 0), ivec2(1));
}

vec4 fetchSceneSpecular(vec2 uv, ivec2 specSize) {
    ivec2 px = clamp(ivec2(uv * vec2(specSize)), ivec2(0), specSize - 1);
    return texelFetch(lumiSpecAtlas, px, 0);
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
    vec2 st = faceIdx < 2u ? p.zy : (faceIdx < 4u ? p.xz : p.xy);
    return mix(st, 1.0 - st, bvec2(faceIdx == 0u || faceIdx == 5u, faceIdx != 2u));
}

// Sodium offsets both ends of an atlas interval by half an input step.
// Use the compact encoding only when all four captured corners round-trip.
const float TERRAIN_UV_INSET = 0.125 / 65536.0;

vec2 compactFaceUV(uint desc, vec2 st, vec2 invAtlasSize) {
    uint xf = faceUVTransform(desc);
    vec2 uv = (xf & 4u) != 0u ? st.yx : st;
    uv = mix(uv, 1.0 - uv, bvec2((xf & 2u) != 0u, (xf & 1u) != 0u));
    vec2 origin = vec2(faceTile(desc)) / 512.0;
    vec2 span = float(faceSizePixels(desc)) * invAtlasSize;
    return origin + TERRAIN_UV_INSET + uv * (span - 2.0 * TERRAIN_UV_INSET);
}

// st is canonical for the face. The source corner and the first edge
// establish the actual diagonal, even for flipped or non-affine material UVs.
uint nextFaceMaterial(uint desc) {
    if (extendedFace(desc)) return FACE_DATA(faceRecord(desc), 2u).y;
    return 0u;
}

vec2 mappedFaceUV(uint record, vec2 st, out uint tint, inout bool tinted, inout float emission) {
    uvec4 meta = FACE_DATA(record, 2u);
    vec2 p = mix(st, 1.0 - st, bvec2((meta.x & (1u << 25u)) != 0u, (meta.x & (1u << 26u)) != 0u));
    if ((meta.z & (1u << 29u)) != 0u) p = p.yx;
    bool second = p.y > p.x;
    vec4 a = uintBitsToFloat(FACE_DATA(record, 0u));
    vec4 b = uintBitsToFloat(FACE_DATA(record, 1u));
    tint = second ? meta.w : meta.z;
    if (second) {
        tinted = meta.x >> 31u != 0u;
        emission = float((meta.x >> 27u) & 15u) / 15.0;
    }
    return a.xy * (1.0 - max(p.x, p.y)) + b.xy * min(p.x,p.y)
         + (second ? b.zw : a.zw) * abs(p.x - p.y);
}

vec2 decodeFaceAtlasUV(uint desc, uint faceIdx, vec3 localPos, vec2 invAtlasSize,
                       inout uint tint, out bool isTinted, out bool isTranslucent, out float emissive) {
    vec2 st = saturate(faceLocalST(faceIdx, localPos));
    decodeFaceMaterial(desc, isTinted, isTranslucent, emissive);
    if (extendedFace(desc)) return mappedFaceUV(faceRecord(desc), st, tint, isTinted, emissive);
    return compactFaceUV(desc, st, invAtlasSize);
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
// Quantizing endpoints before differencing keeps both diagonal ends
// exact on the same lattice. Bit 31 marks a single affine quad.
// Bit 30 identifies a registered opposite side. Each side owns its UVs.
const uint PRIM_SECOND_HALF = 1u << 28u;
const uint PRIM_SHARED = 1u << 29u;  // traversal.x
const uint SHARED_MATERIAL = 1u << 31u;
bool sharedGeometry(uint bits) { return (bits & PRIM_SHARED) != 0u; }
bool sharedMaterial(uvec4 material) { return (material.w & SHARED_MATERIAL) != 0u; }

// Wide originals and their cell aliases share the same material record.
// Only identity queries follow it. Surface shading uses the actual hit cell.
uvec4 sharedSceneMaterial(uint wide, uint source, uint slot, uint flags) {
    return uvec4(wide, source, slot, flags | SHARED_MATERIAL);
}

uint sceneSourceIndex(uint id, uvec4 material) {
    return sharedMaterial(material) ? material.y : id;
}

ivec3 sceneSourceCell(ivec3 cell, uvec4 material) {
    if (!sharedMaterial(material)) return cell;
    return sceneCell(material.z);
}

// Visibility has already rejected the direct index before reading the material.
bool sceneAliasOf(uvec4 material, uint endpoint) {
    return sharedMaterial(material) && material.y == endpoint;
}

const uint PRIM_QUAD = 0x80000000u;
// Both windings are present, each with its own texture mapping.
const uint PRIM_HAS_REVERSE = 0x40000000u;
bool hasReverseFace(uint bits) { return (bits & PRIM_HAS_REVERSE) != 0u; }
bool isSceneQuad(uint edgeZ) { return (edgeZ & PRIM_QUAD) != 0u; }

vec3 sceneSnorm(vec3 p) { return roundEven(p * 16384.0); }

// Each directly encoded coordinate is a 15-bit atlas location and the
// direction of its inset. Off-lattice coordinates retain the original floats.
uint packTerrainUV(vec2 uv) {
    uvec2 q = uvec2(clamp(floor(uv * 65536.0), vec2(0.0), vec2(65535.0)));
    return q.x | (q.y << 16u);
}

bool directTerrainUV(vec2 uv) {
    return all(equal(unpackTerrainUV(packTerrainUV(uv)), uv));
}

// With the first side and the diagonal as a basis, the two coordinates
// of a rectangle are (u+v, v). The source triangles meet at u=0.
bool coversTerrainPrimitive(uint bits, float u, float v) {
    float x = u + v;
    if (x > 1.0001 || v < -1e-4) return false;
    if (isSceneQuad(bits)) return x >= -1e-4 && v <= 1.0001;
    return (bits & PRIM_SECOND_HALF) != 0u ? u > 0.0 : u >= 0.0;
}

// Pack & unpack Track 2 compact non-cube triangle (48 bytes).
const uint PRIM_EMISSION_SHIFT = 24u;
const uint PRIM_TRANSLUCENT_BIT = 28u;
const uint PRIM_WATER_BIT = 29u;
const uint PRIM_CUTOUT_BIT = 30u;

ScenePrim packScenePrim(vec3 p0, vec3 e1, vec3 e2, vec2 uv0, vec2 uv1, vec2 uv2, vec3 tintSrgb, uint emissive4, bool isTranslucent, bool isWater, uint nextIdx) {
    ScenePrim pr;
    uvec3 a = uvec3(ivec3(sceneSnorm(p0))) & 65535u;
    uvec3 b = uvec3(ivec3(sceneSnorm(e1))) & 65535u;
    uvec3 c = uvec3(ivec3(sceneSnorm(e2))) & 65535u;
    pr.geo = uvec4(a.x, a.z, b.y, c.x) | (uvec4(a.y, b.x, b.z, c.y) << 16u);
    uint packedZ = c.z;
    pr.traversal = uvec4(packedZ, nextIdx, nextIdx, 0u);
    uint rgb = packUnorm4x8(vec4(saturate(tintSrgb), 0.0)) & 0x00ffffffu;
    uint flags = rgb | ((emissive4 & 15u) << PRIM_EMISSION_SHIFT)
                     | (uint(isTranslucent) << PRIM_TRANSLUCENT_BIT) | (uint(isWater) << PRIM_WATER_BIT);
    pr.material = uvec4(packTerrainUV(uv0), packTerrainUV(uv1), packTerrainUV(uv2), flags);
    return pr;
}

// Decode triangle geometry without reading UVs or material flags.
void unpackScenePrimGeo(uvec4 geo, uint packedEdgeZ, out vec3 p0, out vec3 e1, out vec3 e2) {

    if (sharedGeometry(packedEdgeZ)) {
        // The link owns its cell-relative translation. Edges and UVs live
        // once in the immutable source, independently of all cell links.
        vec4 a = uintBitsToFloat(WIDE_DATA(geo.w, 1u));
        p0 = uintBitsToFloat(geo.xyz);
        e1 = a.xyz;
        e2 = vec3(a.w, uintBitsToFloat(WIDE_DATA(geo.w, 2u).xy));
        return;
    }
    ivec4 lo = ivec4(geo << 16u) >> 16;
    ivec4 hi = ivec4(geo) >> 16;
    p0 = vec3(lo.x, hi.x, lo.y) / 16384.0;
    e1 = vec3(hi.y, lo.z, hi.z) / 16384.0;
    e2 = vec3(lo.w, hi.w, int(packedEdgeZ << 16u) >> 16) / 16384.0;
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
    if (sharedMaterial(material)) {
        uv0 = uintBitsToFloat(WIDE_DATA(material.x, 2u).zw);
        vec4 pair = uintBitsToFloat(WIDE_DATA(material.x, 3u));
        uv1 = pair.xy;
        uv2 = pair.zw;
        return;
    }
    uv0 = unpackTerrainUV(material.x);
    uv1 = unpackTerrainUV(material.y);
    uv2 = unpackTerrainUV(material.z);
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
