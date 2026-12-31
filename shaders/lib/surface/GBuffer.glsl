#ifndef LUMI_GBUFFER_GLSL
#define LUMI_GBUFFER_GLSL

#include "/lib/core/Color.glsl"
// ---- Material Packing / Unpacking (G-Buffer) ----
struct GBufferMat {
    vec3  albedo;
    vec3  geoNormal;
    vec3  shadeNormal;
    float roughness;
    float f0;
    float emission;
    float skyLight;
    float blockLight;
    float vertexAO;
    bool  gridLightmapFace;
    float sss;
    bool  isFoliage;
    float ao;
    bool  isHand;
    bool  isEntity;
};

// Keep both lightmap channels beside the normal for the face reconstruction:
// neighbours need only a depth fetch and a single surface fetch.
uvec2 packGBuffer1(vec3 geoNormal, vec3 shadeNormal, vec2 lightmap, float vertexAO, bool gridFace) {
    uint packedNormals = lumiPackNormal16(geoNormal) | (lumiPackNormal16(shadeNormal) << 16u);
    return uvec2(packedNormals, packGBufferLight(lightmap, vertexAO, gridFace));
}

void unpackGBufferSpec(uint word, out float roughness, out float f0) {
    roughness = gBufferRoughness(word);
    f0 = float((word >> 8u) & 255u) * (1.0 / 255.0);
}

void unpackGBufferNormals(uint word, out vec3 geoNormal, out vec3 shadeNormal) {
    geoNormal   = lumiUnpackNormal16(word & 65535u);
    shadeNormal = lumiUnpackNormal16(word >> 16u);
}

GBufferMat readGBuffer(ivec2 pixel) {
    uvec2 g0 = texelFetch(colortex1, pixel, 0).rg;
    uvec2 g1 = texelFetch(colortex2, pixel, 0).rg;
    vec4  c0 = unpackUnorm4x8(g0.x);

    GBufferMat m;
    m.albedo      = srgbToLinear(c0.rgb);
    m.ao          = c0.a;
    vec3 faceLight = unpackGBufferLight(g1.y);
    m.blockLight  = faceLight.x;
    m.skyLight    = faceLight.y;
    m.vertexAO    = faceLight.z;
    m.gridLightmapFace = gBufferIsGridFace(g1.y);
    unpackGBufferSpec(g0.y, m.roughness, m.f0);
    m.emission    = float((g0.y >> 16u) & 127u) * (1.0 / 127.0);
    m.isEntity    = gBufferIsEntity(g0.y);
    m.isHand      = gBufferIsHand(g0.y);
    uint s3       = (g0.y >> 25u) & 7u;
    m.isFoliage   = (s3 >= 4u);
    m.sss         = m.isFoliage ? (float(s3 - 3u) * 0.25) : (float(s3) * (1.0 / 3.0));
    unpackGBufferNormals(g1.x, m.geoNormal, m.shadeNormal);
    return m;
}

// Geometry-only G-buffer reads skip albedo unpacking and conversion in the denoisers.
void readGBufferNormals(ivec2 pixel, out vec3 geoNormal, out vec3 shadeNormal) {
    uint g1 = texelFetch(colortex2, pixel, 0).r;
    unpackGBufferNormals(g1, geoNormal, shadeNormal);
}

void readGBufferRoughHand(ivec2 pixel, out float roughness, out bool isHand) {
    uint w1 = texelFetch(colortex1, pixel, 0).g;
    roughness = gBufferRoughness(w1);
    isHand    = gBufferIsHand(w1);
}

void readGBufferSpecMask(ivec2 pixel, out float roughness, out float f0, out bool isHand) {
    uint w1 = texelFetch(colortex1, pixel, 0).g;
    unpackGBufferSpec(w1, roughness, f0);
    isHand    = gBufferIsHand(w1);
}

void readGBufferFlags(ivec2 pixel, out bool isHand, out bool isEntity) {
    uint w1 = texelFetch(colortex1, pixel, 0).g;
    isEntity = gBufferIsEntity(w1);
    isHand   = gBufferIsHand(w1);
}

#endif
