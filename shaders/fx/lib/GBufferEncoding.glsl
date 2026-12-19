#ifndef FX_LIB_GBUFFER_ENCODING_GLSL
#define FX_LIB_GBUFFER_ENCODING_GLSL

// colortex1.g. Callers that only need flags can keep their single-word fetch.
const uint GBUFFER_ENTITY_BIT = 1u << 23u;
const uint GBUFFER_HAND_BIT   = 1u << 24u;

bool gBufferIsEntity(uint word) { return (word & GBUFFER_ENTITY_BIT) != 0u; }
bool gBufferIsHand(uint word)   { return (word & GBUFFER_HAND_BIT) != 0u; }
float gBufferRoughness(uint word) { return float(word & 255u) * (1.0 / 255.0); }

// colortex1.r: albedo RGB8 | material AO8
// colortex1.g: roughness8 | F0_8 | emission7 | entity1 | hand1 | SSS/foliage3 | unused4
uvec2 packGBuffer0(vec3 albedoSrgb, float roughness, float f0, float emission,
                   float sss, bool isFoliage, float ao, bool isHand, bool isEntity) {
    uint w0 = packUnorm4x8(vec4(albedoSrgb, ao));
    uint r8 = uint(round(clamp(roughness, 0.0, 1.0) * 255.0));
    uint f8 = uint(round(clamp(f0, 0.0, 1.0) * 255.0));
    uint e7 = uint(round(clamp(emission, 0.0, 1.0) * 127.0));
    uint flags = (isEntity ? GBUFFER_ENTITY_BIT : 0u) | (isHand ? GBUFFER_HAND_BIT : 0u);
    uint s3 = uint(clamp(round(sss * 3.0), 0.0, 3.0)) + (isFoliage ? 4u : 0u);
    return uvec2(w0, r8 | (f8 << 8u) | (e7 << 16u) | flags | (s3 << 25u));
}

// colortex2.g: block light8 | sky light8 | vertex AO8 | unused7 | grid face1
const uint GBUFFER_GRID_FACE_BIT = 1u << 31u;

uint packGBufferLight(vec2 lightmap, float vertexAO, bool gridFace) {
    return packUnorm4x8(vec4(lightmap, vertexAO, 0.0)) | (gridFace ? GBUFFER_GRID_FACE_BIT : 0u);
}

bool gBufferIsGridFace(uint word) { return (word & GBUFFER_GRID_FACE_BIT) != 0u; }

#endif
