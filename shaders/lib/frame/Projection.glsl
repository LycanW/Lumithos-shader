#ifndef LUMI_PROJECTION_GLSL
#define LUMI_PROJECTION_GLSL

// All camera paths see the same two samples, including previous-frame reprojection.
vec2 currentTaaJitterPx() { return lumiFrame.jitterPx.xy; }
vec2 prevTaaJitterPx()    { return lumiFrame.jitterPx.zw; }
vec2 currentTaaJitterNdc() { return currentTaaJitterPx() * (2.0 * texelSize()); }
vec2 prevTaaJitterNdc()    { return prevTaaJitterPx() * (2.0 * texelSize()); }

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

vec3 viewToWorld(vec3 viewPos) {
    return (gbufferModelViewInverse * vec4(viewPos, 1.0)).xyz;
}

#endif
