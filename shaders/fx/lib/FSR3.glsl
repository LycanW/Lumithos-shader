#ifndef LIB_FSR3_GLSL
#define LIB_FSR3_GLSL

// Official AMD FidelityFX FSR 3.1.4 Upscaler common constants, math, and atlas layout (MIT).
// Reference: GPUOpen-LibrariesAndSDKs/FidelityFX-SDK Kits/FidelityFX/upscalers/fsr3/include/gpu/fsr3upscaler/*

#include "/fx/lib/Reprojection.glsl"
#include "/fx/lib/Camera.glsl"
#include "/fx/lib/DistantDepth.glsl"

float fsr3SceneDepth(ivec2 px, float nativeDepth, bool opaqueOnly) {
    #ifdef LOD_MOD_ACTIVE
        bool native = nativeDepth < 0.999999;
        float z = native ? linearizeDepth(nativeDepth) : 0.0;
        if (opaqueOnly && native) return extendedDepth(z);
        vec3 lodView;
        bool hasLod = opaqueOnly ? distantViewAt(LOD_DEPTH_OPAQUE, px, lodView) : distantViewAt(LOD_DEPTH_LIVE, px, lodView);
        if (hasLod && (!native || -lodView.z < z)) {
            // Native opaque fragments own overlap pixels. Only a visible LOD
            // translucent in front of them can supply a nearer motion depth.
            vec3 lodOpaque;
            if (!native || !distantViewAt(LOD_DEPTH_OPAQUE, px, lodOpaque) || lodView.z > lodOpaque.z)
                z = -lodView.z;
        }
        return z > 0.0 ? extendedDepth(z) : 1.0;
    #else
        return nativeDepth;
    #endif
}

// ---- Official AMD FSR 3.1.4 Constants ----
const float FSR3_FP16_MIN                    = 6.10e-05;
const float FSR3_FP16_MAX                    = 65504.0;
const float FSR3_EPSILON                     = FSR3_FP16_MIN;
const float FSR3_TONEMAP_EPSILON             = FSR3_FP16_MIN;
const float FSR3_FP32_MIN                    = 1.175494351e-38;
const float FSR3_FP32_MAX                    = 3.402823466e+38;

const float FSR3_RECON_DEPTH_BILINEAR_THRESH = FSR3_EPSILON * 10.0;
const float FSR3_UPSAMPLE_LANCZOS_SCALE      = 1.0 / 16.0;
const float FSR3_AVG_LANCZOS_WEIGHT_PER_FRAME = 0.74 * FSR3_UPSAMPLE_LANCZOS_SCALE;
const float FSR3_LOCK_THRESHOLD              = 1.0;
const float FSR3_LOCK_MAX                    = 2.0;

// Official AMD FSR 3.1.4 host defaults (ffx_fsr3upscaler.cpp)
const float FSR3_VELOCITY_FACTOR             = 1.0;
const float FSR3_ACCUM_ADDED_PER_FRAME       = 1.0 / 3.0;
const float FSR3_MIN_DISOCCLUSION_ACCUM      = -1.0 / 3.0;

// ---- Reconstructed Previous Nearest Depth SSBO (binding 7) ----
// Stores (0x3F800000u - floatBitsToUint(depth)) so zero-initialized SSBO = 1.0 (far plane)
// and atomicMax finds the bit-exact nearest depth in [0.0, 1.0].
layout(std430, binding = 7) coherent buffer Fsr3ReconDepthBuffer {
    uint depthEnc[];
} fsr3ReconDepth;

uint fsr3EncodeDepth(float d) {
    return 0x3F800000u - floatBitsToUint(clamp(d, 0.0, 1.0));
}

float fsr3DecodeDepth(uint enc) {
    return uintBitsToFloat(0x3F800000u - min(enc, 0x3F800000u));
}

uint fsr3ReconDepthIndex(ivec2 px, ivec2 rRes) {
    return uint(px.y) * uint(rRes.x) + uint(px.x);
}

// ---- Atlas Tile Offsets (zero extra custom images beyond Iris's 16-image cap) ----
// taaHistImg (3x3 display tiles, persistent):
//   Row 0: [0]=InternalColor+Lock even, [1]=InternalColor+Lock odd, [2]=RCAS final HDR
//   Row 1: [0]=LumaHistory even (rRes), [1]=LumaHistory odd (rRes), [2]=NewLocks (dRes)
//   Row 2: [0]=CurrLuma+Accum even (rRes), [1]=CurrLuma+Accum odd (rRes)
//   At 1:1 with LUMI_FSR_NATIVE_AA, NewLocks use the state tiles' blue channel instead.
ivec2 fsr3HistTileOff(int side, ivec2 dRes)       { return ivec2(side * dRes.x, 0); }
ivec2 fsr3RcasTileOff(ivec2 dRes)                 { return ivec2(2 * dRes.x, 0); }
ivec2 fsr3LumaHistTileOff(int side, ivec2 dRes)   { return ivec2(side * dRes.x, dRes.y); }
ivec2 fsr3NewLocksTileOff(ivec2 dRes)             { return ivec2(2 * dRes.x, dRes.y); }
ivec2 fsr3StateTileOff(int side, ivec2 dRes)      { return ivec2(side * dRes.x, 2 * dRes.y); }

// scratchImg (2x1 display tiles, transient per-frame before Bloom):
//   Tile (0, 0) [rRes]: ResolvedInputColor (rgb = un-exposed HDR, a = currLuma or -1.0 for hand)
//   Tile (1, 0) [rRes]: RawMasksAndFarthestDepth (r = reactive, g = transComp, b = farthestDepthMeters, a = prevHandOrMirrorFlag)
ivec2 fsr3RawMaskTileOff(ivec2 dRes)              { return ivec2(dRes.x, 0); }

// diffuseWorkImg (2x2 display tiles, transient per-frame in composite):
//   Tile (0, 0) [rRes]: DilatedReactiveMasks (r=REACTIVE, g=DISOCCLUSION, b=SHADING_CHANGE, a=ACCUMULATION)
//   Tile (1, 0) [rRes]: ShadingChangePyramid mips 0/1/2 + FarthestDepthMip1 (in mip0.b)
//   Tile (0, 1) [rRes]: LumaInstability (r = fLumaInstabilityFactor)
ivec2 fsr3DilatedMasksTileOff()                   { return ivec2(0, 0); }
ivec2 fsr3LumaInstabTileOff(ivec2 dRes)           { return ivec2(0, dRes.y); }

ivec2 fsr3ScMip0Size(ivec2 rRes)                  { return max(rRes >> 1, ivec2(1)); }
ivec2 fsr3ScMip1Size(ivec2 rRes)                  { return max(fsr3ScMip0Size(rRes) >> 1, ivec2(1)); }
ivec2 fsr3ScMip2Size(ivec2 rRes)                  { return max(fsr3ScMip1Size(rRes) >> 1, ivec2(1)); }

ivec2 fsr3ScMip0Off(ivec2 dRes)                   { return ivec2(dRes.x, 0); }
ivec2 fsr3ScMip1Off(ivec2 dRes, ivec2 rRes)       { return ivec2(dRes.x + fsr3ScMip0Size(rRes).x + 2, 0); }
ivec2 fsr3ScMip2Off(ivec2 dRes, ivec2 rRes)       { return ivec2(dRes.x + fsr3ScMip0Size(rRes).x + 2, fsr3ScMip1Size(rRes).y + 2); }

// ---- Official AMD FSR 3.1.4 Math Helpers ----
float fsr3Exposure(sampler2D exposureTexSampler) {
    #if DEBUG_VIEW == 0
        return max(cameraExposure(exposureTexSampler), 1e-4);
    #else
        return max(float(EXPOSURE), 1e-4);
    #endif
}

float fsr3RgbToLuma(vec3 linearRgb) {
    return dot(linearRgb, vec3(0.2126, 0.7152, 0.0722));
}

float fsr3MinDividedByMax(float v0, float v1, float onZeroReturnValue) {
    float m = max(v0, v1);
    return (m != 0.0) ? (min(v0, v1) / m) : onZeroReturnValue;
}

float fsr3MinDividedByMax(float v0, float v1) {
    float m = max(v0, v1);
    return (m != 0.0) ? (min(v0, v1) / m) : 0.0;
}

float fsr3Get4KVelocity(vec2 mv) {
    return length(mv * vec2(3840.0, 2160.0));
}

float fsr3ReconDepthMvPxThreshold(float nearestDepthInMeters) {
    return mix(0.25, 0.75, saturate(nearestDepthInMeters / 100.0));
}

bool fsr3IsUvInside(vec2 uv) {
    return (uv.x >= 0.0 && uv.x <= 1.0) && (uv.y >= 0.0 && uv.y <= 1.0);
}

bool fsr3IsOnScreen(ivec2 pos, ivec2 sz) {
    return pos.x >= 0 && pos.y >= 0 && pos.x < sz.x && pos.y < sz.y;
}

// Official FSR 3.1.4 ComputeHrPosFromLrPos
ivec2 fsr3ComputeHrPosFromLrPos(ivec2 lrPos, vec2 jitterPx, ivec2 rRes, ivec2 dRes) {
    vec2 srcJitteredPos = vec2(lrPos) + 0.5 - jitterPx;
    vec2 lrPosInHr = (srcJitteredPos / vec2(rRes)) * vec2(dRes);
    return ivec2(floor(lrPosInHr));
}

// Clamped bilinear fetch inside an atlas sub-rectangle [origin, origin + size - 1] (zero cross-tile bleed).
vec4 fsr3SampleRectBilinear(sampler2D tex, vec2 uv, ivec2 origin, ivec2 rectSize) {
    vec2 pos = clamp(uv * vec2(rectSize), vec2(0.5), vec2(rectSize) - 0.5) - 0.5;
    ivec2 base = ivec2(floor(pos));
    vec2 f = pos - vec2(base);
    ivec2 maxPx = rectSize - 1;
    vec4 t00 = texelFetch(tex, origin + clamp(base + ivec2(0, 0), ivec2(0), maxPx), 0);
    vec4 t10 = texelFetch(tex, origin + clamp(base + ivec2(1, 0), ivec2(0), maxPx), 0);
    vec4 t01 = texelFetch(tex, origin + clamp(base + ivec2(0, 1), ivec2(0), maxPx), 0);
    vec4 t11 = texelFetch(tex, origin + clamp(base + ivec2(1, 1), ivec2(0), maxPx), 0);
    return mix(mix(t00, t10, f.x), mix(t01, t11, f.x), f.y);
}

vec3 fsr3Tonemap(vec3 rgb) {
    return rgb / (max(max(0.0, rgb.r), max(rgb.g, rgb.b)) + 1.0);
}

vec3 fsr3InverseTonemap(vec3 rgb) {
    return rgb / max(FSR3_TONEMAP_EPSILON, 1.0 - max(rgb.r, max(rgb.g, rgb.b)));
}

float fsr3Lanczos2ApproxSq(float x2) {
    x2 = min(x2, 4.0);
    float a = (2.0 / 5.0) * x2 - 1.0;
    float b = (1.0 / 4.0) * x2 - 1.0;
    return ((25.0 / 16.0) * a * a - (25.0 / 16.0 - 1.0)) * (b * b);
}

float fsr3Lanczos2ApproxNoClamp(float x) {
    float x2 = x * x;
    float a = (2.0 / 5.0) * x2 - 1.0;
    float b = (1.0 / 4.0) * x2 - 1.0;
    return ((25.0 / 16.0) * a * a - (25.0 / 16.0 - 1.0)) * (b * b);
}

vec4 fsr3Lanczos2Approx4(vec4 c0, vec4 c1, vec4 c2, vec4 c3, float f) {
    float w0 = fsr3Lanczos2ApproxNoClamp(-1.0 - f);
    float w1 = fsr3Lanczos2ApproxNoClamp( 0.0 - f);
    float w2 = fsr3Lanczos2ApproxNoClamp( 1.0 - f);
    float w3 = fsr3Lanczos2ApproxNoClamp( 2.0 - f);
    return (w0 * c0 + w1 * c1 + w2 * c2 + w3 * c3) / (w0 + w1 + w2 + w3);
}

// Sentinel in taaHistTex.a marking first-person hand pixels (never blended into world history).
const float FSR3_HAND_HISTORY_SENTINEL = -1.5;

vec4 fsr3ReadHistoryTap(sampler2D tex, ivec2 pos, ivec2 maxPx, ivec2 tileOff, vec4 fallback) {
    vec4 s = texelFetch(tex, clamp(pos, ivec2(0), maxPx) + tileOff, 0);
    return (s.a < FSR3_HAND_HISTORY_SENTINEL || any(isnan(s)) || any(isinf(s))) ? fallback : s;
}

vec4 fsr3LanczosHistoryWeights(float f) {
    return vec4(fsr3Lanczos2ApproxNoClamp(-1.0 - f), fsr3Lanczos2ApproxNoClamp(0.0 - f),
                fsr3Lanczos2ApproxNoClamp(1.0 - f), fsr3Lanczos2ApproxNoClamp(2.0 - f));
}

vec4 fsr3FilterHistory4(vec4 c0, vec4 c1, vec4 c2, vec4 c3, vec4 w, float total) {
    return (w.x * c0 + w.y * c1 + w.z * c2 + w.w * c3) / total;
}

// Official AMD FidelityFX FSR 3.1.4 16-tap 4x4 separable Lanczos2 history reprojection
// with 2x2 deringing clamp and first-person hand-tap isolation.
vec4 fsr3FetchHistoryBicubic(sampler2D tex, vec2 coord, ivec2 res, ivec2 tileOff, out bool validHistory) {
    validHistory = true;
    vec2 texelCoord = coord * vec2(res) - 0.5;
    vec2 p = floor(texelCoord);
    vec2 f = texelCoord - p;
    ivec2 base = ivec2(p);
    ivec2 maxPx = res - 1;

    vec4 t11 = texelFetch(tex, clamp(base + ivec2(0, 0), ivec2(0), maxPx) + tileOff, 0);
    vec4 t21 = texelFetch(tex, clamp(base + ivec2(1, 0), ivec2(0), maxPx) + tileOff, 0);
    vec4 t12 = texelFetch(tex, clamp(base + ivec2(0, 1), ivec2(0), maxPx) + tileOff, 0);
    vec4 t22 = texelFetch(tex, clamp(base + ivec2(1, 1), ivec2(0), maxPx) + tileOff, 0);

    bool ok11 = (t11.a >= FSR3_HAND_HISTORY_SENTINEL) && !any(isnan(t11)) && !any(isinf(t11));
    bool ok21 = (t21.a >= FSR3_HAND_HISTORY_SENTINEL) && !any(isnan(t21)) && !any(isinf(t21));
    bool ok12 = (t12.a >= FSR3_HAND_HISTORY_SENTINEL) && !any(isnan(t12)) && !any(isinf(t12));
    bool ok22 = (t22.a >= FSR3_HAND_HISTORY_SENTINEL) && !any(isnan(t22)) && !any(isinf(t22));

    if (!(ok11 && ok21 && ok12 && ok22)) {
        vec4 w = vec4((1.0 - f.x) * (1.0 - f.y), f.x * (1.0 - f.y), (1.0 - f.x) * f.y, f.x * f.y);
        w *= vec4(ok11, ok21, ok12, ok22);
        float support = dot(w, vec4(1.0));
        if (support <= 1e-4) {
            validHistory = false;
            return vec4(0.0);
        }
        return (t11 * w.x + t21 * w.y + t12 * w.z + t22 * w.w) / support;
    }

    // Reuse the column weights and keep taps explicit to avoid an indexed local array.
    vec4 wx = fsr3LanczosHistoryWeights(f.x);
    float sx = wx.x + wx.y + wx.z + wx.w;
    vec4 row0 = fsr3FilterHistory4(
        fsr3ReadHistoryTap(tex, base + ivec2(-1, -1), maxPx, tileOff, t11),
        fsr3ReadHistoryTap(tex, base + ivec2( 0, -1), maxPx, tileOff, t11),
        fsr3ReadHistoryTap(tex, base + ivec2( 1, -1), maxPx, tileOff, t21),
        fsr3ReadHistoryTap(tex, base + ivec2( 2, -1), maxPx, tileOff, t21), wx, sx);
    vec4 row1 = fsr3FilterHistory4(
        fsr3ReadHistoryTap(tex, base + ivec2(-1, 0), maxPx, tileOff, t11), t11, t21,
        fsr3ReadHistoryTap(tex, base + ivec2( 2, 0), maxPx, tileOff, t21), wx, sx);
    vec4 row2 = fsr3FilterHistory4(
        fsr3ReadHistoryTap(tex, base + ivec2(-1, 1), maxPx, tileOff, t12), t12, t22,
        fsr3ReadHistoryTap(tex, base + ivec2( 2, 1), maxPx, tileOff, t22), wx, sx);
    vec4 row3 = fsr3FilterHistory4(
        fsr3ReadHistoryTap(tex, base + ivec2(-1, 2), maxPx, tileOff, t12),
        fsr3ReadHistoryTap(tex, base + ivec2( 0, 2), maxPx, tileOff, t12),
        fsr3ReadHistoryTap(tex, base + ivec2( 1, 2), maxPx, tileOff, t22),
        fsr3ReadHistoryTap(tex, base + ivec2( 2, 2), maxPx, tileOff, t22), wx, sx);
    vec4 colorXY = fsr3Lanczos2Approx4(row0, row1, row2, row3, f.y);

    vec4 deringingMin = min(min(t11, t21), min(t12, t22));
    vec4 deringingMax = max(max(t11, t21), max(t12, t22));
    return clamp(colorXY, deringingMin, deringingMax);
}

#endif
