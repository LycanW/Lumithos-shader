#version 430 compatibility

// Official AMD FidelityFX FSR 3.1.4 Pass 6: RCAS (Robust Contrast Adaptive Sharpening, MIT).
// Reference: ffx_fsr3upscaler_rcas.h + ffx_fsr1.h (FSR_RCAS_DENOISE = 1).
// Runs at full display resolution (displayRes) only when RCAS_ACTIVE is enabled.
// Reads resolved HDR color from taaHistTex tile (currSide, 0) and writes sharpened HDR to tile (2, 0).
#include "/lib/FSR3.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
const vec2 workGroupsRender = vec2(1.0, 1.0);

uniform sampler2D taaHistTex;
uniform sampler2D exposureTex;

layout(rgba16f) uniform writeonly image2D taaHistImg;

float rcasLuma(vec3 c) {
    return 0.5 * c.g + 0.25 * (c.r + c.b);
}

void main() {
    ivec2 px = ivec2(gl_GlobalInvocationID.xy);
    ivec2 dRes = displayRes();
    if (any(greaterThanEqual(px, dRes))) return;

    int currSide = frameCounter & 1;
    ivec2 srcOff = fsr3HistTileOff(currSide, dRes);
    ivec2 dstOff = fsr3RcasTileOff(dRes);

    vec4 eRaw = texelFetch(taaHistTex, px + srcOff, 0);
    if (eRaw.a < FSR3_HAND_HISTORY_SENTINEL || float(RCAS_SHARPNESS) <= 1e-4) {
        imageStore(taaHistImg, px + dstOff, roundHalf(vec4(max(eRaw.rgb, vec3(0.0)), eRaw.a)));
        return;
    }

    float exposure = fsr3Exposure(exposureTex);
    ivec2 maxPx = dRes - 1;

    vec4 bRaw = texelFetch(taaHistTex, clamp(px + ivec2( 0, -1), ivec2(0), maxPx) + srcOff, 0);
    vec4 dRaw = texelFetch(taaHistTex, clamp(px + ivec2(-1,  0), ivec2(0), maxPx) + srcOff, 0);
    vec4 fRaw = texelFetch(taaHistTex, clamp(px + ivec2( 1,  0), ivec2(0), maxPx) + srcOff, 0);
    vec4 hRaw = texelFetch(taaHistTex, clamp(px + ivec2( 0,  1), ivec2(0), maxPx) + srcOff, 0);

    vec3 e = max(eRaw.rgb, vec3(0.0)) * exposure;
    vec3 b = (bRaw.a < FSR3_HAND_HISTORY_SENTINEL) ? e : max(bRaw.rgb, vec3(0.0)) * exposure;
    vec3 d = (dRaw.a < FSR3_HAND_HISTORY_SENTINEL) ? e : max(dRaw.rgb, vec3(0.0)) * exposure;
    vec3 f = (fRaw.a < FSR3_HAND_HISTORY_SENTINEL) ? e : max(fRaw.rgb, vec3(0.0)) * exposure;
    vec3 h = (hRaw.a < FSR3_HAND_HISTORY_SENTINEL) ? e : max(hRaw.rgb, vec3(0.0)) * exposure;

    // FSR_RCAS_DENOISE noise detection in perceptual luma space.
    float bL = rcasLuma(b);
    float dL = rcasLuma(d);
    float eL = rcasLuma(e);
    float fL = rcasLuma(f);
    float hL = rcasLuma(h);

    float nz = 0.25 * (bL + dL + fL + hL) - eL;
    float rangeL = max(max(max(bL, dL), max(fL, hL)), eL) - min(min(min(bL, dL), min(fL, hL)), eL);
    nz = saturate(abs(nz) / max(rangeL, 1e-5));
    nz = -0.5 * nz + 1.0;

    // Compress to display [0, 1] for official RCAS lobe bounds, then invert cleanly.
    vec3 eT = fsr3Tonemap(e);
    vec3 bT = fsr3Tonemap(b);
    vec3 dT = fsr3Tonemap(d);
    vec3 fT = fsr3Tonemap(f);
    vec3 hT = fsr3Tonemap(h);

    vec3 mn4 = min(min(bT, dT), min(fT, hT));
    vec3 mx4 = max(max(bT, dT), max(fT, hT));

    vec3 hitMin = mn4 / max(4.0 * mx4, vec3(1e-5));
    vec3 hitMax = (1.0 - mx4) / min(4.0 * mn4 - 4.0, vec3(-1e-5));
    vec3 lobeRGB = max(-hitMin, hitMax);
    float lobe = max(-(0.25 - 1.0 / 16.0), min(maxOf(lobeRGB), 0.0));

    // Official AMD RCAS sharpness mapping: 0.0 -> 0.0, 1.0 -> max lobe.
    float sharp = exp2(-2.0 * (1.0 - saturate(float(RCAS_SHARPNESS))));
    lobe *= sharp * nz;

    vec3 outT = (lobe * (bT + dT + fT + hT) + eT) / (4.0 * lobe + 1.0);
    vec3 outHdr = max(fsr3InverseTonemap(clamp(outT, vec3(0.0), vec3(0.9999))) / exposure, vec3(0.0));
    if (any(isnan(outHdr)) || any(isinf(outHdr))) outHdr = max(eRaw.rgb, vec3(0.0));

    imageStore(taaHistImg, px + dstOff, roundHalf(vec4(outHdr, eRaw.a)));
}
