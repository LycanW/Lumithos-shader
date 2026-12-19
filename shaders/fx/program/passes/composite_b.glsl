
// Official AMD FidelityFX FSR 3.1.4 Pass 3: PrepareReactivity + ShadingChange + NewLocks (MIT).
// Reference: ffx_fsr3upscaler_shading_change.h + ffx_fsr3upscaler_prepare_reactivity.h
// Runs at render resolution (renderRes).
// - ComputeDisocclusions using ReconstructedPrevDepth SSBO.
// - ComputeShadingChange from ShadingChangePyramid mips 0..2 + 3x3 DilateReactiveMasks.
// - ComputeMotionDivergence + DilateTransparencyAndCompositionMasks.
// - UpdateAccumulation -> persists (currLuma, nextAccumulation) to taaHistImg tile (currSide, 2).
// - ComputeThinFeatureConfidence -> writes NewLocks to taaHistImg tile (2, 1).
// - Writes DilatedReactiveMasks (REACTIVE, DISOCCLUSION, SHADING_CHANGE, ACCUMULATION) -> diffuseWorkImg tile (0, 0).
#include "/fx/lib/FSR3.glsl"

layout(local_size_x = 8, local_size_y = 8) in;

uniform sampler2D scratchTex;
uniform sampler2D lightGuideTex;
uniform sampler2D diffuseWorkTex;
uniform sampler2D taaHistTex;
uniform sampler2D exposureTex;

layout(rgba16f) uniform writeonly image2D diffuseWorkImg;
layout(rgba16f) uniform writeonly image2D taaHistImg;

// Official AMD FSR 3.1.4 ComputeDisocclusions (ffx_fsr3upscaler_prepare_reactivity.h).
float computeDisocclusions(vec2 uv, vec2 mv, float currentDepthViewSpace, ivec2 rRes) {
    float nearestDepthInMeters = min(currentDepthViewSpace, FSR3_FP16_MAX);
    float reconMvThresh = fsr3ReconDepthMvPxThreshold(nearestDepthInMeters);
    mv *= float(fsr3Get4KVelocity(mv) > reconMvThresh);

    vec2 reprojectedUv = uv + mv;
    vec2 pxSample = reprojectedUv * vec2(rRes) - 0.5;
    ivec2 basePos = ivec2(floor(pxSample));
    vec2 frac = pxSample - vec2(basePos);

    ivec2 offsets[4] = ivec2[4](ivec2(0, 0), ivec2(1, 0), ivec2(0, 1), ivec2(1, 1));
    float weights[4] = float[4](
        (1.0 - frac.x) * (1.0 - frac.y),
        frac.x * (1.0 - frac.y),
        (1.0 - frac.x) * frac.y,
        frac.x * frac.y
    );

    float fDisocclusion = 0.0;
    float fWeightSum = 0.0;
    bool bPotentialDisocclusion = true;

    for (int i = 0; i < 4 && bPotentialDisocclusion; ++i) {
        ivec2 samplePos = clamp(basePos + offsets[i], ivec2(0), rRes - 1);
        float w = weights[i];
        if (w > FSR3_RECON_DEPTH_BILINEAR_THRESH) {
            float prevRawDepth = fsr3DecodeDepth(fsr3ReconDepth.depthEnc[fsr3ReconDepthIndex(samplePos, rRes)]);
            float prevNearestDepthViewSpace = sceneViewDepth(prevRawDepth);
            float fDepthDifference = currentDepthViewSpace - prevNearestDepthViewSpace;

            bPotentialDisocclusion = bPotentialDisocclusion && (fDepthDifference > FSR3_FP32_MIN);
            if (bPotentialDisocclusion) {
                float fHalfViewportWidth = length(vec2(rRes) * 0.5);
                float fDepthThreshold = max(currentDepthViewSpace, prevNearestDepthViewSpace);
                const float Ksep = 1.37e-05;
                float fRequiredDepthSeparation = Ksep * fHalfViewportWidth * fDepthThreshold;

                fDisocclusion += saturate(fRequiredDepthSeparation / fDepthDifference) * w;
                fWeightSum += w;
            }
        }
    }

    return (bPotentialDisocclusion && fWeightSum > 0.0) ? saturate(1.0 - fDisocclusion / fWeightSum) : 0.0;
}

// Official AMD FSR 3.1.4 ComputeMotionDivergence (ffx_fsr3upscaler_prepare_reactivity.h).
float computeMotionDivergence(vec2 uv, vec2 mv, float currentDepthSample, ivec2 rRes) {
    ivec2 reprojPos = clamp(ivec2((uv + mv) * vec2(rRes)), ivec2(0), rRes - 1);
    vec4 reprojData = texelFetch(lightGuideTex, reprojPos, 0);
    float reprojDepth = reprojData.b;
    vec2 reprojMv = reprojData.rg;

    float reprojVelocity = fsr3Get4KVelocity(reprojMv);
    float currVelocity = fsr3Get4KVelocity(mv);
    if (currVelocity <= FSR3_FP32_MIN) return 0.0;

    float nucleusDepthInMeters = sceneViewDepth(reprojDepth);
    float currentDepthInMeters = sceneViewDepth(currentDepthSample);

    float fDistanceFactor = fsr3MinDividedByMax(nucleusDepthInMeters, currentDepthInMeters);
    float fVelocityFactor = saturate(currVelocity / 10.0);
    return (1.0 - saturate(reprojVelocity / currVelocity)) * fDistanceFactor * fVelocityFactor;
}

// Official AMD FSR 3.1.4 ShadingChange (ffx_fsr3upscaler_shading_change.h).
float computeShadingChange(vec2 uv, ivec2 dRes, ivec2 rRes) {
    vec2 s0 = fsr3SampleRectBilinear(diffuseWorkTex, uv, fsr3ScMip0Off(dRes), fsr3ScMip0Size(rRes)).rg;
    vec2 s1 = fsr3SampleRectBilinear(diffuseWorkTex, uv, fsr3ScMip1Off(dRes, rRes), fsr3ScMip1Size(rRes)).rg;
    vec2 s2 = fsr3SampleRectBilinear(diffuseWorkTex, uv, fsr3ScMip2Off(dRes, rRes), fsr3ScMip2Size(rRes)).rg;

    float sc = max(abs(s0.x * s0.y), max(abs(s1.x * s1.y), abs(s2.x * s2.y)));
    return saturate(sc);
}

// Official AMD FSR 3.1.4 ComputeThinFeatureConfidence (ffx_fsr3upscaler_prepare_reactivity.h).
float computeThinFeatureConfidence(ivec2 px, ivec2 rRes, float exposure) {
    const ivec2 sampleOffsets[9] = ivec2[9](
        ivec2( 0,  0),
        ivec2(-1, -1), ivec2( 0, -1), ivec2( 1, -1),
        ivec2(-1,  0),                ivec2( 1,  0),
        ivec2(-1,  1), ivec2( 0,  1), ivec2( 1,  1)
    );

    float samples[9];
    float lumaMin = FSR3_FP32_MAX;
    float lumaMax = FSR3_FP32_MIN;
    ivec2 maxR = rRes - 1;

    for (int i = 0; i < 9; ++i) {
        ivec2 q = clamp(px + sampleOffsets[i], ivec2(0), maxR);
        float rawLuma = texelFetch(scratchTex, q, 0).a;
        if (rawLuma < -0.5) return 0.0; // Never lock on first-person hand boundary.
        samples[i] = rawLuma * exposure;
        lumaMin = min(lumaMin, samples[i]);
        lumaMax = max(lumaMax, samples[i]);
    }

    float lumaRange = lumaMax - lumaMin;
    if (lumaRange <= FSR3_FP16_MIN || lumaMax <= FSR3_FP16_MIN) return 0.0;

    const float fThreshold = 0.9;
    float dissimilarMin = FSR3_FP32_MAX;
    float dissimilarMax = 0.0;

    uint patternMask = 1u; // bit 0 = nucleus
    const uint rejectionMasks[4] = uint[4](
        (1u << 1u) | (1u << 2u) | (1u << 4u) | 1u, // Upper left
        (1u << 2u) | (1u << 3u) | (1u << 5u) | 1u, // Upper right
        (1u << 4u) | (1u << 6u) | (1u << 7u) | 1u, // Lower left
        (1u << 5u) | (1u << 7u) | (1u << 8u) | 1u  // Lower right
    );

    for (int i = 1; i < 9; ++i) {
        float diff = abs(samples[i] - samples[0]) / lumaRange;
        if (diff < fThreshold) {
            patternMask |= (1u << uint(i));
        } else {
            dissimilarMin = min(dissimilarMin, samples[i]);
            dissimilarMax = max(dissimilarMax, samples[i]);
        }
    }

    bool isRidge = (samples[0] > dissimilarMax) || (samples[0] < dissimilarMin);
    if (!isRidge) return 0.0;

    for (int i = 0; i < 4; ++i) {
        if ((patternMask & rejectionMasks[i]) == rejectionMasks[i]) {
            return 0.0;
        }
    }

    return 1.0 - lumaMin / lumaMax;
}

void main() {
    ivec2 px = ivec2(gl_GlobalInvocationID.xy);
    ivec2 rRes = renderRes();
    if (any(greaterThanEqual(px, rRes))) return;

    ivec2 dRes = displayRes();
    int currSide = frameCounter & 1;
    int prevSide = currSide ^ 1;
    ivec2 currStateOff = fsr3StateTileOff(currSide, dRes);
    ivec2 prevStateOff = fsr3StateTileOff(prevSide, dRes);
    ivec2 rawMaskOff = fsr3RawMaskTileOff(dRes);

    vec4 colorAndLuma = texelFetch(scratchTex, px, 0);
    if (colorAndLuma.a < -0.5) {
        imageStore(diffuseWorkImg, px + fsr3DilatedMasksTileOff(), vec4(1.0, 1.0, 0.0, 0.0));
        imageStore(taaHistImg, px + currStateOff, vec4(0.0));
        return;
    }

    float currLuma = max(colorAndLuma.a, 0.0);
    vec2 uv = (vec2(px) + 0.5) / vec2(rRes);
    vec4 mvAndDepth = texelFetch(lightGuideTex, px, 0);
    vec2 mv = mvAndDepth.rg;
    float dilatedDepth = mvAndDepth.b;
    vec4 rawMasks = texelFetch(scratchTex, px + rawMaskOff, 0);

    float fDisocclusion = computeDisocclusions(uv, mv, sceneViewDepth(dilatedDepth), rRes);
    fDisocclusion = max(fDisocclusion, rawMasks.a); // Include prev-hand & entity-reflection pose invalidation.

    float fShadingChange = computeShadingChange(uv, dRes, rRes);
    #ifndef LUMI_FSR_ZERO_RAW_REACTIVE_MASK
        // Official AMD FSR 3.1.4 3x3 DilateReactiveMasks.
        float dilatedReactive = 0.0;
        ivec2 maxR = rRes - 1;
        for (int y = -1; y <= 1; ++y) {
            for (int x = -1; x <= 1; ++x) {
                ivec2 q = clamp(px + ivec2(x, y), ivec2(0), maxR);
                dilatedReactive = max(dilatedReactive, texelFetch(scratchTex, q + rawMaskOff, 0).r);
            }
        }
        fShadingChange = max(dilatedReactive, fShadingChange);
    #endif
    float fMotionDivergence = computeMotionDivergence(uv, mv, dilatedDepth, rRes);
    float fDilatedTransComp = fsr3SampleRectBilinear(scratchTex, uv, rawMaskOff, rRes).g;
    float fFinalReactiveness = max(fMotionDivergence, fDilatedTransComp);

    // Official AMD FSR 3.1.4 UpdateAccumulation (ffx_fsr3upscaler_prepare_reactivity.h).
    vec2 reprojectedUv = uv + mv;
    float fAccumulation = 0.0;
    if (frameCounter > 1 && fsr3IsUvInside(reprojectedUv)) {
        fAccumulation = saturate(fsr3SampleRectBilinear(taaHistTex, reprojectedUv, prevStateOff, rRes).g);
    }
    fAccumulation = mix(fAccumulation, 0.0, fShadingChange);
    fAccumulation = mix(fAccumulation, min(FSR3_MIN_DISOCCLUSION_ACCUM, fAccumulation), fDisocclusion);
    fAccumulation *= float(round(fAccumulation * 100.0) > 1.0);

    float nextAccumulation = saturate(fAccumulation + FSR3_ACCUM_ADDED_PER_FRAME);
    imageStore(diffuseWorkImg, px + fsr3DilatedMasksTileOff(), roundHalf(vec4(fFinalReactiveness, fDisocclusion, fShadingChange, fAccumulation)));

    float exposure = fsr3Exposure(exposureTex);
    float lockStrength = computeThinFeatureConfidence(px, rRes, exposure);
    #ifdef LUMI_FSR_NATIVE_AA
        // At 1:1, jitter strictly inside (-0.5, 0.5) maps the lock to the same pixel.
        // Overwrite it with the state each frame, including zero for a rejected lock.
        float newLock = lockStrength > (1.0 / 100.0) ? lockStrength : 0.0;
        imageStore(taaHistImg, px + currStateOff, roundHalf(vec4(currLuma, nextAccumulation, newLock, 0.0)));
    #else
        imageStore(taaHistImg, px + currStateOff, roundHalf(vec4(currLuma, nextAccumulation, 0.0, 0.0)));
        // Official AMD FSR 3.1.4 Thin-Feature NewLocks scatter.
        if (lockStrength > (1.0 / 100.0)) {
            ivec2 hrPos = fsr3ComputeHrPosFromLrPos(px, getTaaJitterPx(frameCounter), rRes, dRes);
            if (fsr3IsOnScreen(hrPos, dRes)) {
                imageStore(taaHistImg, hrPos + fsr3NewLocksTileOff(dRes), roundHalf(vec4(lockStrength, 0.0, 0.0, 0.0)));
            }
        }
    #endif
}
