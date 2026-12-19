#ifndef LIB_RESOURCES_GLSL
#define LIB_RESOURCES_GLSL

#include "/lib/Config.glsl"
#include "/fx/lib/Common.glsl"
#include "/fx/lib/GBufferEncoding.glsl"
#include "/fx/lib/FsrHistoryLayout.glsl"

// ---- Standard Iris Uniforms ----
uniform int   frameCounter;
uniform float frameTime;
uniform float frameTimeCounter;
uniform float viewWidth;
uniform float viewHeight;
uniform float near;
uniform float far;
#ifdef DISTANT_HORIZONS
uniform float dhFarPlane;
#endif
#ifdef VOXY
uniform int vxRenderDistance;
#endif
uniform float rainStrength;
uniform float wetness;
uniform int   isEyeInWater;
uniform ivec2 eyeBrightnessSmooth;
uniform int   heldItemId;
uniform int   heldBlockLightValue;
uniform int   heldItemId2;
uniform int   heldBlockLightValue2;
uniform float sunAngle;
uniform float shadowAngle;
uniform int   worldTime;
uniform int   worldDay;
uniform ivec2 atlasSize;
uniform ivec3 cameraPositionInt;
uniform ivec3 previousCameraPositionInt;
uniform vec3  cameraPosition;
uniform vec3  cameraPositionFract;
uniform vec3  previousCameraPositionFract;
uniform vec3  cameraVelocity;
uniform vec3  sunPosition;
uniform vec3  moonPosition;
uniform vec3  shadowLightPosition;
uniform mat4  gbufferModelView;
uniform mat4  gbufferModelViewInverse;
uniform mat4  gbufferProjection;
uniform mat4  gbufferProjectionInverse;
uniform mat4  gbufferPreviousModelView;
uniform mat4  gbufferPreviousProjection;
uniform mat4  shadowModelView;
uniform mat4  shadowModelViewInverse;
uniform mat4  shadowProjection;
uniform mat4  shadowProjectionInverse;

// ---- Standard Samplers ----
uniform sampler2D  colortex0;
uniform usampler2D colortex1;
uniform usampler2D colortex2;
uniform sampler2D  colortex3;
uniform sampler2D  colortex4;
uniform sampler2D  colortex5;
uniform sampler2D  depthtex0;
uniform sampler2D  depthtex1;
uniform sampler2D  shadowtex0;
uniform sampler2D  shadowtex1;
uniform sampler2D  shadowcolor0;
uniform sampler2D  colortex14; // blocks atlas
uniform sampler2D  colortex15; // blocks_s specular atlas

// ---- Voxel Grid & 64-Way Occupancy Hierarchy ----
#ifdef STAGE_VOXEL_GRID_WRITE
    layout(r16ui) uniform uimage3D voxelGridImg;
#else
    uniform usampler3D voxelGridTex;
#endif

#ifdef STAGE_BRICK_WRITE
    layout(r8ui) uniform uimage3D brickOccImg;
#else
    uniform usampler3D brickOccTex;
#endif

#ifdef STAGE_SUPER_WRITE
    layout(r8ui) uniform uimage3D superOccImg;
#else
    uniform usampler3D superOccTex;
#endif

// ---- Physical Atmosphere LUTs (Hillaire 2020: Transmittance, Multi-Scattering, Sky-View) ----
#ifdef STAGE_ATMO_TRANS_WRITE
    layout(rgba16f) uniform image2D atmoTransImg;
#else
    uniform sampler2D atmoTransTex;
#endif

#ifdef STAGE_ATMO_MULTI_WRITE
    layout(rgba16f) uniform image2D atmoMultiImg;
#else
    uniform sampler2D atmoMultiTex;
#endif

#ifdef STAGE_ATMO_SKY_WRITE
    layout(rgba16f) uniform writeonly image2D atmoSkyImg;
#else
    uniform sampler2D atmoSkyTex;
#endif

// ---- Volumetric cloud resources ----
#ifdef VOLUMETRIC_CLOUDS
const ivec2 CLOUD_SKY_RES = ivec2(128, 64);
#ifdef STAGE_NUBIS_WEATHER_WRITE
    layout(rg16f) uniform writeonly image2D colorimg11;
#elif defined(STAGE_CLOUD_NOISE_WRITE)
    layout(rgba8) uniform writeonly image2D colorimg11;
#else
    uniform sampler2D colortex11; // Periodic cloud atlas
#endif
#ifdef STAGE_CLOUD_SKY_WRITE
    layout(rgba16f) uniform writeonly image2D colorimg10;
#else
    uniform sampler2D colortex10; // 128x64 cloud reflection dome
#endif
#if CLOUD_MODE == 1
    #ifdef STAGE_CLOUD_LIGHT_WRITE
        layout(rgba16f) uniform writeonly image2D colorimg12;
    #else
        uniform sampler2D colortex12;
    #endif
#endif
#endif

// ---- Track 1: Direct-Addressed 6-Face Full-Cube Surface Pool (32 bytes/voxel, ZERO spinlocks!) ----
struct SurfaceVoxel {
    uint face[6];    // +X, -X, +Y, -Y, +Z, -Z
    uint tintAndSky; // rgb8 tint | sky4 << 24 | flags4 << 28
    uint primHead;   // Low 21 bits: primitive head or PRIM_END. High bits: see EmitterStorage.glsl.
};

#include "/fx/lib/VoxelSceneAccess.glsl"

layout(std430, binding = 0) REFLECTION_GEOMETRY_ACCESS buffer SurfacePoolBuffer {
    SurfaceVoxel surfaces[];
} surfacePool;

SurfaceVoxel readSurface(uint slot) {
    SurfaceVoxel sv = surfacePool.surfaces[slot];
    sv.primHead &= PRIM_END;
    return sv;
}

uint voxelLinearIndex(ivec3 v) {
    return voxelNodeIndex(v, VOXEL_RES_XZ);
}

#include "/fx/lib/VoxelPrimitivePool.glsl"

// Iris discovers boolean shader options through #ifdef and #ifndef.
#ifdef ENTITY_REFLECTIONS
#ifdef SPECULAR_REFLECTIONS
#define ENTITY_REFLECTIONS_ENABLED
const int HELD_TORCH_ID = 20100;
const int LOCAL_PLAYER_ENTITY_ID = 30101;
const float HELD_LIGHT_MOMENT_SCALE = 1048576.0;
const uint MAX_ENTITY_PRIMITIVES = 16384u;
const uint ENTITY_TEXEL_CAPACITY = 1048576u;
const uint ENTITY_BRICK_WORDS = (VOXEL_BRICK_COUNT + 31) / 32;
const uint ENTITY_SUPER_WORDS = (VOXEL_SUPER_COUNT + 31) / 32;
#ifdef TAA_ENABLED
    #define ENTITY_REFLECTION_HISTORY
    const uint ENTITY_POSE_BITS = 22u;
    const uint ENTITY_POSE_WORDS = 1u << (ENTITY_POSE_BITS - 5u);
#endif

layout(std430, binding = 5) REFLECTION_GEOMETRY_ACCESS buffer EntityPoolBuffer {
    ivec4 heldLightMoments[2]; // View-space first moment and emitting weight, in fixed point.
    uint texelCount;
    uint words[];
} entityPool;

const uint ENTITY_OCCUPIED_BASE = TOTAL_VOXELS;
const uint ENTITY_BRICK_BASE = ENTITY_OCCUPIED_BASE + MAX_ENTITY_PRIMITIVES;
const uint ENTITY_SUPER_BASE = ENTITY_BRICK_BASE + ENTITY_BRICK_WORDS;
const uint ENTITY_TEXEL_BASE = ENTITY_SUPER_BASE + ENTITY_SUPER_WORDS;

// Each region is an lvalue so capture can use SSBO atomics at the same address as tracing.
#define ENTITY_HEAD(i)          entityPool.words[(i)]
#define ENTITY_OCCUPIED_SLOT(i) entityPool.words[ENTITY_OCCUPIED_BASE + (i)]
#define ENTITY_BRICK_BITS(i)    entityPool.words[ENTITY_BRICK_BASE + (i)]
#define ENTITY_SUPER_BITS(i)    entityPool.words[ENTITY_SUPER_BASE + (i)]
#define ENTITY_TEXEL(i)         entityPool.words[ENTITY_TEXEL_BASE + (i)]
#ifdef ENTITY_REFLECTION_HISTORY
    const uint ENTITY_POSE_BASE = ENTITY_TEXEL_BASE + ENTITY_TEXEL_CAPACITY;
    #define ENTITY_POSE_BITS_AT(i) entityPool.words[ENTITY_POSE_BASE + (i)]
#endif

#ifdef ENTITY_REFLECTION_HISTORY
    uint entityPoseWord(uint pose, int frame) {
        return uint(frame & 1) * ENTITY_POSE_WORDS + (pose >> 5u);
    }
#endif
#endif
#endif

// Entities occupy the tail of the shared buffer when their reflections are enabled.
uint terrainPrimitiveCapacity() {
    uint capacity = primitiveCapacity();
#ifdef ENTITY_REFLECTIONS_ENABLED
    return capacity - min(capacity, MAX_ENTITY_PRIMITIVES);
#else
    return capacity;
#endif
}

#include "/lib/EmitterStorage.glsl"

// ---- Coordinate Space & Render-Scale Helpers ----
ivec2 displayRes()       { return ivec2(viewWidth, viewHeight); }
vec2  displaySize()      { return vec2(viewWidth, viewHeight); }
vec2  displayTexelSize() { return vec2(1.0 / viewWidth, 1.0 / viewHeight); }

uniform float renderScaleFactor;
uniform int fsrJitterPhaseCount;

ivec2 renderRes() {
    #ifdef VOXY
        return max(ivec2(displaySize() * renderScaleFactor), ivec2(1));
    #else
        return max(ivec2(floor(displaySize() * renderScaleFactor + 0.5)), ivec2(1));
    #endif
}

// Render-resolution dimensions (active bottom-left sub-rectangle of G-Buffer / deferred targets).
vec2 screenSize()       { return vec2(renderRes()); }
vec2 texelSize()        { return 1.0 / screenSize(); }
vec2 renderScaleRatio() { return screenSize() / displaySize(); }

// The first row in scratch and taaHist pairs diffuse (left) with glossy (right).
ivec2 lightPairPixel(ivec2 p, bool glossy) {
    return p + ivec2(glossy ? displayRes().x : 0, 0);
}

// Ping-pong tile offset for prevGuideImg (2x1 tiles at renderRes).
ivec2 prevGuideOffset(int frame) {
    return ivec2((frame & 1) * renderRes().x, 0);
}

// Display-resolution HDR for metering, bloom and presentation.
ivec2 cameraHdrTileOffset(ivec2 res) {
    #ifdef RCAS_ACTIVE
        return fsr3RcasTileOff(res);
    #else
        return fsr3HistTileOff(frameCounter & 1, res);
    #endif
}

// FSR 3.1 Halton(2, 3) subpixel jitter (1-based phase, exact across vertex/deferred/TAAU).
float haltonSeq(int index, int base) {
    float f = 1.0;
    float r = 0.0;
    int i = index;
    while (i > 0) {
        f /= float(base);
        r += f * float(i % base);
        i /= base;
    }
    return r;
}


// Subpixel jitter in [-0.5, +0.5] render pixels.
vec2 getTaaJitterPx(int frame) {
    #ifdef TAA_ENABLED
        int n = fsrJitterPhaseCount;
        int phase = ((frame % n + n) % n) + 1;
        return vec2(haltonSeq(phase, 2), haltonSeq(phase, 3)) - 0.5;
    #else
        return vec2(0.0);
    #endif
}

// Subpixel jitter in render-space NDC ([-1/rw, +1/rw]).
vec2 getTaaJitterNdc(int frame) {
    return getTaaJitterPx(frame) * (2.0 * texelSize());
}

vec2 currentTaaJitterNdc() { return getTaaJitterNdc(frameCounter); }
vec2 prevTaaJitterNdc()    { return getTaaJitterNdc(max(frameCounter - 1, 0)); }

// Clip-safe render sub-rectangle + subpixel jitter transform (never divides by clipPos.w).
vec4 applyRenderScaleClip(vec4 clipPos, bool applyJitter) {
    vec2 scale = renderScaleRatio();
    vec2 jitNdc = applyJitter ? currentTaaJitterNdc() : vec2(0.0);
    clipPos.xy = clipPos.xy * scale + clipPos.w * (jitNdc * scale + scale - 1.0);
    return clipPos;
}

vec3 screenToView(vec3 screenPos) {
    vec3 ndc = screenPos * 2.0 - 1.0;
    #ifdef TAA_ENABLED
        ndc.xy -= currentTaaJitterNdc();
    #endif
    vec4 vp = gbufferProjectionInverse * vec4(ndc, 1.0);
    return vp.xyz / vp.w;
}

vec3 screenSkyDirection(vec2 uv) {
    return normalize(mat3(gbufferModelViewInverse) * screenToView(vec3(uv, 1.0)));
}

// Fast exact perspective unprojection (4 scalar muls + 1 rcp instead of 16-FMA mat4*vec4!).
// Expects already-unjittered NDC XY and raw [0,1] depth buffer value.
vec3 fastScreenToViewNdc(vec2 ndcXY, float depth) {
    float ndcZ = depth * 2.0 - 1.0;
    float invW = 1.0 / (gbufferProjectionInverse[2][3] * ndcZ + gbufferProjectionInverse[3][3]);
    return vec3(
        gbufferProjectionInverse[0][0] * ndcXY.x,
        gbufferProjectionInverse[1][1] * ndcXY.y,
        gbufferProjectionInverse[3][2]
    ) * invW;
}

vec3 viewToScreen(vec3 viewPos) {
    vec4 cp = gbufferProjection * vec4(viewPos, 1.0);
    vec3 ndc = cp.xyz / cp.w;
    #ifdef TAA_ENABLED
        ndc.xy += currentTaaJitterNdc();
    #endif
    return ndc * 0.5 + 0.5;
}

// Fast exact linear view-space depth (-viewPos.z > 0) using 1 FMA + 1 RCP (no mat4 multiply!).
float linearizeDepth(float depth) {
    float ndcZ = depth * 2.0 - 1.0;
    return -gbufferProjectionInverse[3][2] / max(gbufferProjectionInverse[2][3] * ndcZ + gbufferProjectionInverse[3][3], 1e-6);
}

vec2 smoothedEyeLightmap() {
    return saturate(vec2(eyeBrightnessSmooth) / 240.0);
}

// A channel at zero must not carry hand lighting from the previous location.
vec2 handLightmapAtEye(ivec2 current) {
    return smoothedEyeLightmap() * vec2(greaterThan(current, ivec2(0)));
}

vec3 viewToWorld(vec3 viewPos) {
    return (gbufferModelViewInverse * vec4(viewPos, 1.0)).xyz;
}

// The fractional camera translation is already in shifted. Keep the large block
// origin in integer space, including when the offset is negative.
ivec3 worldBlockFromShifted(vec3 shifted) {
    return cameraPositionInt + ivec3(floor(shifted));
}

vec3 worldToVoxelPos(vec3 worldPos) {
    return worldPos + cameraPositionFract + VOXEL_GRID_CENTER;
}

ivec3 worldToVoxelCell(vec3 worldPos) {
    return ivec3(floor(worldToVoxelPos(worldPos)));
}

vec3 voxelToWorldPos(vec3 voxelPos) {
    return voxelPos - cameraPositionFract - VOXEL_GRID_CENTER;
}

// x: sky and diffuse bounces; y: locally sampled emitters. Keep the emitter
// transition narrower so its remaining trace weight can carry both signals.
vec2 rasterDiffuseWeights(vec3 worldPos) {
    #ifndef DIFFUSE_PATH_TRACING
        return vec2(1.0);
    #else
        vec3 voxel = worldToVoxelPos(worldPos);
        vec3 edge = min(voxel, vec3(VOXEL_RES_XZ, VOXEL_RES_Y, VOXEL_RES_XZ) - voxel);
        return 1.0 - smoothstep(vec2(0.0), vec2(16.0, 10.0), vec2(minOf(edge)));
    #endif
}

bool inVoxelBounds(ivec3 v) {
    return all(greaterThanEqual(v, ivec3(0))) && all(lessThan(v, ivec3(VOXEL_RES_XZ, VOXEL_RES_Y, VOXEL_RES_XZ)));
}

// ---- Shadow Space Distortion (adaptive radial focus preserves near texel density up to 320m) ----
float shadowDistortBias() {
    return clamp(24.0 / shadowDistance, 0.10, 0.15);
}

float shadowDistortFactor(vec2 xy) {
    float b = shadowDistortBias();
    return (1.0 - b) * length(xy) + b;
}

vec2 distortShadowXY(vec2 xy) {
    return xy / shadowDistortFactor(xy);
}

// ---- Sun / Sky Directions ----
#ifdef LUMITHOS_END
uniform vec3 endFlashPosition;
uniform float endFlashIntensity;
#endif

vec3 getShadowLightDir() {
    #ifdef LUMITHOS_END
        vec3 flash = mat3(gbufferModelViewInverse) * endFlashPosition;
        return dot(flash, flash) > 0.01 ? normalize(flash) : vec3(0.0, 1.0, 0.0);
    #elif defined(LUMITHOS_NETHER)
        // No celestial directional light, but callers still need a finite
        // direction. Do not disable shadow: it also voxelizes the scene.
        return vec3(0.0, 1.0, 0.0);
    #else
    return normalize(mat3(gbufferModelViewInverse) * shadowLightPosition);
    #endif
}

vec3 getSunDir() {
    return normalize(mat3(gbufferModelViewInverse) * sunPosition);
}

bool isNight() {
    return sunAngle > 0.5;
}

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

// colortex1.r: albedoRGB8 | skyLight8
// colortex1.g: rough8 | f0_8 | emit7 | isEntity(1b) | isHand(1b) | sss+foliage(3b: 0=none, 1..3=solid SSS, 4..7=foliage SSS) | ao(4b)
uvec2 packGBuffer0(vec3 albedoSrgb, float roughness, float f0, float emission, float skyLight, float sss, bool isFoliage, float ao, bool isHand, bool isEntity) {
    uint w0 = packUnorm4x8(vec4(saturate(albedoSrgb), saturate(skyLight)));
    uint r8 = uint(round(saturate(roughness) * 255.0));
    uint f8 = uint(round(saturate(f0) * 255.0));
    uint e7 = uint(round(saturate(emission) * 127.0));
    uint flags = (isEntity ? GBUFFER_ENTITY_BIT : 0u) | (isHand ? GBUFFER_HAND_BIT : 0u);
    uint s3 = uint(clamp(round(saturate(sss) * 3.0), 0.0, 3.0)) + (isFoliage ? 4u : 0u);
    uint a4 = uint(round(saturate(ao) * 15.0)) & 15u;
    uint w1 = r8 | (f8 << 8u) | (e7 << 16u) | flags | ((s3 & 7u) << 25u) | (a4 << 28u);
    return uvec2(w0, w1);
}

// Keep both lightmap channels beside the normal for the face reconstruction:
// neighbours need only a depth fetch and a single surface fetch.
uvec2 packGBuffer1(vec3 geoNormal, vec3 shadeNormal, vec2 lightmap, float vertexAO, bool gridFace) {
    uint packedNormals = packNormal16(geoNormal) | (packNormal16(shadeNormal) << 16u);
    return uvec2(packedNormals, packUnorm4x8(vec4(lightmap, vertexAO, float(gridFace))));
}

void unpackGBufferSpec(uint word, out float roughness, out float f0) {
    roughness = gBufferRoughness(word);
    f0 = float((word >> 8u) & 255u) * (1.0 / 255.0);
}

void unpackGBufferNormals(uint word, out vec3 geoNormal, out vec3 shadeNormal) {
    geoNormal   = unpackNormal16(word & 65535u);
    shadeNormal = unpackNormal16(word >> 16u);
}

GBufferMat readGBuffer(ivec2 pixel) {
    uvec2 g0 = texelFetch(colortex1, pixel, 0).rg;
    uvec2 g1 = texelFetch(colortex2, pixel, 0).rg;
    vec4  c0 = unpackUnorm4x8(g0.x);

    GBufferMat m;
    m.albedo      = srgbToLinear(c0.rgb);
    m.skyLight    = c0.a;
    vec4 faceLight = unpackUnorm4x8(g1.y);
    m.blockLight  = faceLight.x;
    m.vertexAO    = faceLight.z;
    m.gridLightmapFace = faceLight.w > 0.5;
    unpackGBufferSpec(g0.y, m.roughness, m.f0);
    m.emission    = float((g0.y >> 16u) & 127u) * (1.0 / 127.0);
    m.isEntity    = gBufferIsEntity(g0.y);
    m.isHand      = gBufferIsHand(g0.y);
    uint s3       = (g0.y >> 25u) & 7u;
    m.isFoliage   = (s3 >= 4u);
    m.sss         = m.isFoliage ? (float(s3 - 3u) * 0.25) : (float(s3) * (1.0 / 3.0));
    m.ao          = float((g0.y >> 28u) & 15u) * (1.0 / 15.0);
    unpackGBufferNormals(g1.x, m.geoNormal, m.shadeNormal);
    return m;
}

// Fast geometry-only G-Buffer helpers: skip colortex1 albedo unpack & pow(2.2) inside denoisers/SSRT!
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

// ---- Full LabPBR 1.3 Specular Decode ----
// R: perceptual smoothness -> perceptualRoughness = 1 - R (GGX squares once: alpha = r^2)
// G: raw F0 byte (0..229 dielectric, 230..237 hardcoded metals, 238..255 albedo-tinted metal)
// B: 0..64 porosity [0..1], 65..255 subsurface scattering [0..1]
// A: 1..254 emission [0..1], 0 & 255 = none
float decodeLabPBREmission(float a) {
    return (a > (0.5 / 255.0) && a < (254.5 / 255.0)) ? a : 0.0;
}

void decodeLabPBR(vec4 specTex, out float perceptualRoughness, out float f0Raw, out float porosity, out float sss, out float emission) {
    perceptualRoughness = saturate(1.0 - specTex.r);
    f0Raw = saturate(specTex.g);
    int bCode = int(round(saturate(specTex.b) * 255.0));
    if (bCode <= 64) {
        porosity = float(bCode) * (1.0 / 64.0);
        sss = 0.0;
    } else {
        porosity = 0.0;
        sss = float(bCode - 65) * (1.0 / 190.0);
    }
    emission = decodeLabPBREmission(specTex.a);
}

bool isLabPBRMetal(float f0Raw) {
    return f0Raw >= (229.5 / 255.0);
}

// Explicit texel emission takes precedence, including on metals. Only the block-light fallback is masked.
float surfaceEmission(float pbrEmit, float blockEmit, float f0Raw, vec3 albedoLinear) {
    if (pbrEmit > 0.0 || blockEmit <= 0.0 || isLabPBRMetal(f0Raw)) return pbrEmit;
    return blockEmit * pow(saturate((maxOf(albedoLinear) - 0.15) * (1.0 / 0.85)), 1.5);
}

// Metals always trace specular across the full roughness range [0..1] (since kD = 0);
// dielectrics trace up to SPECULAR_ROUGH_CUTOFF and blend smoothly into diffuseGI above 0.50.
bool usesMirrorDirection(float roughness) {
    return roughness < 0.08;
}

bool hasSpecularTrace(float roughness, float f0Raw, bool isHand) {
    return !isHand && (roughness <= SPECULAR_ROUGH_CUTOFF || isLabPBRMetal(f0Raw));
}

vec3 evalLabPBRF0(float f0Raw, vec3 albedoLinear) {
    int code = int(round(saturate(f0Raw) * 255.0));
    if (code < 230) {
        return vec3(max(f0Raw, 0.02));
    }
    if (code >= 238) {
        return albedoLinear;                               // 238..255: Albedo-tinted metal
    }
    vec3 metalF0;
    if (code == 230)      metalF0 = vec3(0.562, 0.565, 0.578); // Iron
    else if (code == 231) metalF0 = vec3(1.000, 0.766, 0.336); // Gold
    else if (code == 232) metalF0 = vec3(0.913, 0.921, 0.925); // Aluminum
    else if (code == 233) metalF0 = vec3(0.550, 0.556, 0.554); // Chrome
    else if (code == 234) metalF0 = vec3(0.955, 0.637, 0.538); // Copper
    else if (code == 235) metalF0 = vec3(0.632, 0.626, 0.641); // Lead
    else if (code == 236) metalF0 = vec3(0.672, 0.637, 0.585); // Platinum
    else                  metalF0 = vec3(0.972, 0.960, 0.915); // Silver
    // Preserve artist-painted panel seams, rivets, hinges, and crevices in albedo on hardcoded
    // LabPBR metals (230..237) while keeping polished metal faces at 100% physical F0!
    float detail = clamp(maxOf(albedoLinear) * 1.25, 0.04, 1.0);
    return metalF0 * detail;
}

// Flags are derived from completed shadow geometry, before any scene query.
const uint CELL_TERRAIN = 1u;
const uint CELL_OPAQUE_CUBE = 2u;
const uint CELL_ENTITY = 4u;
#include "/fx/lib/VoxelEmptyBounds.glsl"

bool cellHasTerrain(uint descriptor) {
    return (descriptor & CELL_TERRAIN) != 0u;
}

bool hasOpaqueCubeFaces(SurfaceVoxel surface) {
    if (surface.primHead != PRIM_END) return false;
    for (int face = 0; face < 6; ++face) {
        uint desc = surface.face[face];
        if (desc != 0u && !faceIsTranslucent(desc)) return true;
    }
    return false;
}

#ifndef STAGE_VOXEL_GRID_WRITE
bool cellIsOpaqueCube(ivec3 voxel) {
    return inVoxelBounds(voxel) && (texelFetch(voxelGridTex, voxel, 0).r & CELL_OPAQUE_CUBE) != 0u;
}
#endif

#endif
