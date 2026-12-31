// Official AMD FidelityFX FSR 3.1.4 Pass 5: Accumulate (MIT).
// Reference: ffx_fsr3upscaler_accumulate.h + ffx_fsr3upscaler_upsample.h + ffx_fsr3upscaler_reproject.h
// Runs at full display resolution (displayRes) for both 1.0x Native AA and 0.5x..0.77x Upscaling.
#include "/program/IrisBindings.glsl"
#include "/lib/core/Color.glsl"
#include "/lib/core/Half.glsl"
#include "/lib/frame/Projection.glsl"
#include "/lib/upscale/FSR3.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
const vec2 workGroupsRender = vec2(1.0, 1.0);

uniform sampler2D scratchTex;
uniform sampler2D lightGuideTex;
uniform sampler2D diffuseWorkTex;
uniform sampler2D taaHistTex;
uniform sampler2D exposureTex;

layout(rgba16f) uniform writeonly image2D taaHistImg;

struct RectificationBox {
    vec3 boxCenter;
    vec3 boxVec;
    vec3 aabbMin;
    vec3 aabbMax;
    float fBoxCenterWeight;
};

struct AccumulationPassCommonParams {
    ivec2 iPxHrPos;
    vec2  fHrUv;
    vec2  fLrUvJittered;
    vec2  fMotionVector;
    vec2  fReprojectedHrUv;
    float f4KVelocity;
    float fDisocclusion;
    float fReactiveMask;
    float fShadingChange;
    float fAccumulation;
    float fLumaInstabilityFactor;
    float fFarthestDepthInMeters;
    bool  bIsNewSample;
};

struct AccumulationPassData {
    RectificationBox clippingBox;
    vec3  fUpsampledColor;
    float fUpsampledWeight;
    vec3  fHistoryColor;
    float fHistoryWeight;
    float fLock;
    float fLockContributionThisFrame;
};

void RectificationBoxAddSample(bool bInitialSample, inout RectificationBox box, vec3 colorSample, float sampleWeight) {
    if (bInitialSample) {
        box.aabbMin = colorSample;
        box.aabbMax = colorSample;
        vec3 weightedSample = colorSample * sampleWeight;
        box.boxCenter = weightedSample;
        box.boxVec = colorSample * weightedSample;
        box.fBoxCenterWeight = sampleWeight;
    } else {
        box.aabbMin = min(box.aabbMin, colorSample);
        box.aabbMax = max(box.aabbMax, colorSample);
        vec3 weightedSample = colorSample * sampleWeight;
        box.boxCenter += weightedSample;
        box.boxVec += colorSample * weightedSample;
        box.fBoxCenterWeight += sampleWeight;
    }
}

void RectificationBoxComputeVarianceBoxData(inout RectificationBox box) {
    box.fBoxCenterWeight = (abs(box.fBoxCenterWeight) > FSR3_FP32_MIN) ? box.fBoxCenterWeight : 1.0;
    box.boxCenter /= box.fBoxCenterWeight;
    box.boxVec /= box.fBoxCenterWeight;
    box.boxVec = sqrt(abs(box.boxVec - box.boxCenter * box.boxCenter));
}

float ComputeMaxKernelWeight(vec2 downscaleFactor) {
    float fKernelSizeBias = 1.0 + (1.0 / downscaleFactor.x - 1.0);
    return min(1.99, fKernelSizeBias);
}

float GetUpsampleLanczosWeight(vec2 fSrcSampleOffset, float fKernelWeight) {
    vec2 biased = fSrcSampleOffset * fKernelWeight;
    return fsr3Lanczos2ApproxSq(dot(biased, biased));
}

#ifdef LUMI_FSR_NATIVE_AA
shared vec2 nativeAaTapWeights[9];

void prepareNativeAaWeights(vec2 jitterPx) {
    if (gl_LocalInvocationIndex < 9u) {
        int tap = int(gl_LocalInvocationIndex);
        ivec2 offset = ivec2(tap % 3, tap / 3) - 1;
        if (jitterPx.x < 0.0) offset.x = -offset.x;
        if (jitterPx.y < 0.0) offset.y = -offset.y;
        vec2 sampleOffset = vec2(offset) - jitterPx;
        nativeAaTapWeights[tap] = vec2(GetUpsampleLanczosWeight(sampleOffset, 1.0),
                                      exp(-2.3 * dot(sampleOffset, sampleOffset)));
    }
    barrier();
}
#endif

// Official AMD FSR 3.1.4 ComputeUpsampledColorAndWeight (ffx_fsr3upscaler_upsample.h).
void ComputeUpsampledColorAndWeight(AccumulationPassCommonParams params, inout AccumulationPassData data,
                                    vec2 downscaleFactor, ivec2 rRes, vec2 jitterPx, float exposure) {
    #ifdef LUMI_FSR_NATIVE_AA
        ivec2 iSrcInputPos = params.iPxHrPos;
        bool bFlipRow = jitterPx.y < 0.0;
        bool bFlipCol = jitterPx.x < 0.0;
    #else
    vec2 fDstOutputPos     = vec2(params.iPxHrPos) + 0.5;
    vec2 fSrcOutputPos     = fDstOutputPos * downscaleFactor;
    ivec2 iSrcInputPos     = ivec2(floor(fSrcOutputPos));
    vec2 fSrcUnjitteredPos = (vec2(iSrcInputPos) + 0.5) - jitterPx;
    vec2 fBaseSampleOffset = fSrcUnjitteredPos - fSrcOutputPos;

    bool bFlipRow = fSrcUnjitteredPos.y > fSrcOutputPos.y;
    bool bFlipCol = fSrcUnjitteredPos.x > fSrcOutputPos.x;
    #endif
    ivec2 offsetTL = ivec2(bFlipCol ? -2 : -1, bFlipRow ? -2 : -1);
    vec2 fOffsetTL = vec2(offsetTL);

    bool bIsInitialSample = (params.fAccumulation == 0.0) || params.bIsNewSample;

    #ifndef LUMI_FSR_NATIVE_AA
    float fKernelBiasMax = ComputeMaxKernelWeight(downscaleFactor);
    float fKernelBiasMin = max(1.0, (1.0 + fKernelBiasMax) * 0.3);
    float fKernelBiasWeight = min(1.0 - params.fDisocclusion * 0.5,
                              min(1.0 - params.fShadingChange,
                                  saturate(data.fHistoryWeight * 5.0)));
    float fKernelBias = mix(fKernelBiasMin, fKernelBiasMax, fKernelBiasWeight);

    const float fRectificationCurveBias = -2.3;
    #endif
    ivec2 maxR = rRes - 1;
    // The first valid tap sets the actual bounds. Initialize the inout
    // object before the first call, including when every tap is clipped.
    data.clippingBox = RectificationBox(vec3(0.0), vec3(0.0), vec3(0.0), vec3(0.0), 0.0);
    bool hasInitial = false;

    for (int row = 0; row < 3; ++row) {
        for (int col = 0; col < 3; ++col) {
            ivec2 sampleColRow = ivec2(bFlipCol ? (3 - col) : col, bFlipRow ? (3 - row) : row);
            #ifdef LUMI_FSR_NATIVE_AA
                vec2 weights = nativeAaTapWeights[row * 3 + col];
            #else
                vec2 fOffset = fOffsetTL + vec2(sampleColRow);
                vec2 fSrcSampleOffset = fBaseSampleOffset + fOffset;
                vec2 weights = vec2(GetUpsampleLanczosWeight(fSrcSampleOffset, fKernelBias),
                                    exp(fRectificationCurveBias * dot(fSrcSampleOffset, fSrcSampleOffset)));
            #endif

            ivec2 iSrcSamplePos = iSrcInputPos + offsetTL + sampleColRow;
            ivec2 iSampleCoord = clamp(iSrcSamplePos, ivec2(0), maxR);
            vec4 rawTap = texelFetch(scratchTex, iSampleCoord, 0);

            // Exclude opaque first-person hand pixels from world upsampling & rectification box.
            if (rawTap.a < -0.5) continue;

            vec3 fRgb = max(rawTap.rgb, vec3(0.0)) * exposure;
            vec3 sampleYcc = bIsInitialSample ? rgbToYCoCg(fsr3Tonemap(fRgb)) : rgbToYCoCg(fRgb);

            float fOnScreenFactor = float(fsr3IsOnScreen(iSrcSamplePos, rRes));

            if (!bIsInitialSample) {
                float fSampleWeight = fOnScreenFactor * weights.x;
                data.fUpsampledColor += sampleYcc * fSampleWeight;
                data.fUpsampledWeight += fSampleWeight;
            }

            float fBoxSampleWeight = weights.y * fOnScreenFactor;
            RectificationBoxAddSample(!hasInitial, data.clippingBox, sampleYcc, fBoxSampleWeight);
            hasInitial = true;
        }
    }

    if (!hasInitial) {
        vec3 fallbackRgb = max(texelFetch(scratchTex, clamp(iSrcInputPos, ivec2(0), maxR), 0).rgb, vec3(0.0)) * exposure;
        vec3 fallbackYcc = rgbToYCoCg(fallbackRgb);
        data.clippingBox.aabbMin = fallbackYcc;
        data.clippingBox.aabbMax = fallbackYcc;
        data.clippingBox.boxCenter = fallbackYcc;
        data.clippingBox.boxVec = vec3(0.0);
        data.clippingBox.fBoxCenterWeight = 1.0;
        data.fUpsampledColor = fallbackYcc;
        data.fUpsampledWeight = 1.0;
        data.fHistoryWeight = 0.0;
        return;
    }

    RectificationBoxComputeVarianceBoxData(data.clippingBox);

    data.fUpsampledWeight *= float(data.fUpsampledWeight > FSR3_EPSILON);

    if (data.fUpsampledWeight > FSR3_EPSILON) {
        data.fUpsampledColor /= data.fUpsampledWeight;
        data.fUpsampledWeight *= FSR3_AVG_LANCZOS_WEIGHT_PER_FRAME;
        // Official FSR 3.1.4 Deringing
        data.fUpsampledColor = clamp(data.fUpsampledColor, data.clippingBox.aabbMin, data.clippingBox.aabbMax);
    }

    // Initial samples using tonemapped upsampling
    if (bIsInitialSample) {
        data.fUpsampledColor = rgbToYCoCg(fsr3InverseTonemap(yCoCgToRgb(data.clippingBox.boxCenter)));
        data.fUpsampledWeight = 1.0;
        data.fHistoryWeight = 0.0;
    }
}

// Official AMD FSR 3.1.4 UpdateLockStatus (ffx_fsr3upscaler_accumulate.h).
void UpdateLockStatus(AccumulationPassCommonParams params, inout AccumulationPassData data, float newLockRaw) {
    data.fLock *= float(!params.bIsNewSample);

    float fLifetimeDecreaseFactor = max(saturate(params.fShadingChange), max(params.fReactiveMask, params.fDisocclusion));
    data.fLock = max(0.0, data.fLock - fLifetimeDecreaseFactor * FSR3_LOCK_MAX);

    data.fLockContributionThisFrame = saturate(saturate(data.fLock - FSR3_LOCK_THRESHOLD) * (FSR3_LOCK_MAX - FSR3_LOCK_THRESHOLD));

    float fNewLockIntensity = newLockRaw * (1.0 - params.fReactiveMask);
    data.fLock = max(0.0, min(data.fLock + fNewLockIntensity, FSR3_LOCK_MAX));

    float fLifetimeDecrease = (0.1 / float(fsrJitterPhaseCount)) * (1.0 - fLifetimeDecreaseFactor);
    data.fLock = max(0.0, data.fLock - fLifetimeDecrease);

    vec2 fEstimatedUvNextFrame = params.fHrUv - params.fMotionVector;
    data.fLock *= float(fsr3IsUvInside(fEstimatedUvNextFrame));
}

// Official AMD FSR 3.1.4 ComputeBaseAccumulationWeight (ffx_fsr3upscaler_accumulate.h).
void ComputeBaseAccumulationWeight(AccumulationPassCommonParams params, inout AccumulationPassData data) {
    float fBaseAccumulation = params.fAccumulation;
    fBaseAccumulation = min(fBaseAccumulation, mix(fBaseAccumulation, 0.15,
                            saturate(max(0.0, (params.f4KVelocity * FSR3_VELOCITY_FACTOR) / 0.5))));
    data.fHistoryWeight = fBaseAccumulation;
}

// Official AMD FSR 3.1.4 RectifyHistory (ffx_fsr3upscaler_accumulate.h).
void RectifyHistory(AccumulationPassCommonParams params, inout AccumulationPassData data) {
    float f4kVelocityFactor    = saturate(params.f4KVelocity / 20.0);
    float fDistanceFactor      = saturate(0.75 - params.fFarthestDepthInMeters / 20.0);
    float fAccumulationFactor  = 1.0 - params.fAccumulation;
    float fReactiveFactor      = pow(params.fReactiveMask, 0.5);
    float fShadingChangeFactor = params.fShadingChange;
    float fBoxScaleT = max(f4kVelocityFactor, max(fDistanceFactor, max(fAccumulationFactor, max(fReactiveFactor, fShadingChangeFactor))));

    float fBoxScale = mix(3.0, 1.0, fBoxScaleT);
    vec3 fScaledBoxVec = data.clippingBox.boxVec * vec3(1.7, 1.0, 1.0) * fBoxScale;

    vec3 fClampedScaledBoxVec = max(fScaledBoxVec, vec3(1.193e-7));
    vec3 fTransformedHistoryColor = (data.fHistoryColor - data.clippingBox.boxCenter) / fClampedScaledBoxVec;

    if (length(fTransformedHistoryColor) > 1.0) {
        vec3 fClampedHistoryColor = normalize(fTransformedHistoryColor);
        vec3 fFinalClampedHistoryColor = (fClampedHistoryColor * fScaledBoxVec) + data.clippingBox.boxCenter;

        float fHistoryContribution = max(params.fLumaInstabilityFactor, data.fLockContributionThisFrame)
                                   * params.fAccumulation * (1.0 - params.fDisocclusion);
        data.fHistoryColor = mix(fFinalClampedHistoryColor, data.fHistoryColor, saturate(fHistoryContribution));
    }
}

// Official AMD FSR 3.1.4 Accumulate (ffx_fsr3upscaler_accumulate.h).
void AccumulateColor(inout AccumulationPassData data) {
    data.fHistoryWeight *= float(data.fHistoryWeight > FSR3_FP16_MIN);
    data.fHistoryWeight = max(FSR3_EPSILON, data.fHistoryWeight + data.fUpsampledWeight);

    data.fUpsampledColor = rgbToYCoCg(fsr3Tonemap(yCoCgToRgb(data.fUpsampledColor)));
    data.fHistoryColor   = rgbToYCoCg(fsr3Tonemap(yCoCgToRgb(data.fHistoryColor)));

    float fAlpha = saturate(data.fUpsampledWeight / data.fHistoryWeight);
    data.fHistoryColor = mix(data.fHistoryColor, data.fUpsampledColor, fAlpha);
    data.fHistoryColor = yCoCgToRgb(data.fHistoryColor);
    data.fHistoryColor = fsr3InverseTonemap(data.fHistoryColor);
}

// Spatial-only Lanczos2 upscale for first-person hand, TAA-disabled, or raw debug views.
vec3 spatialUpscale(ivec2 renderBase, vec2 renderCenter, ivec2 rRes, bool handOnly) {
    vec3 sum = vec3(0.0);
    float wSum = 0.0;
    vec3 minC = vec3(1e20);
    vec3 maxC = vec3(-1e20);
    ivec2 maxR = rRes - 1;
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            ivec2 q = clamp(renderBase + ivec2(x, y), ivec2(0), maxR);
            vec4 tap = texelFetch(scratchTex, q, 0);
            if (handOnly != (tap.a < -0.5)) continue;
            vec3 c = max(tap.rgb, vec3(0.0));
            vec2 offset = (vec2(q) + 0.5) - renderCenter;
            float w = fsr3Lanczos2ApproxSq(dot(offset, offset));
            sum += c * w;
            wSum += w;
            minC = min(minC, c);
            maxC = max(maxC, c);
        }
    }
    if (wSum > 1e-4) return clamp(sum / wSum, minC, maxC);
    return max(texelFetch(scratchTex, clamp(renderBase, ivec2(0), maxR), 0).rgb, vec3(0.0));
}

void main() {
    vec2 jitterPx = currentTaaJitterPx();
    #ifdef LUMI_FSR_NATIVE_AA
        prepareNativeAaWeights(jitterPx);
    #endif
    ivec2 px = ivec2(gl_GlobalInvocationID.xy);
    ivec2 dRes = displayRes();
    if (any(greaterThanEqual(px, dRes))) return;

    ivec2 rRes = renderRes();
    int currSide = frameCounter & 1;
    int prevSide = currSide ^ 1;
    ivec2 currHistOff = fsr3HistTileOff(currSide, dRes);
    ivec2 prevHistOff = fsr3HistTileOff(prevSide, dRes);
    vec2 downscaleFactor = renderScaleRatio();
    vec2 fHrUv = (vec2(px) + 0.5) / vec2(dRes);
    vec2 renderCenter = (vec2(px) + 0.5) * downscaleFactor;
    ivec2 renderBase = clamp(ivec2(floor(renderCenter)), ivec2(0), rRes - 1);

    #ifndef LUMI_SPATIAL_RESOLVE
        #ifdef LUMI_FSR_NATIVE_AA
            float newLockRaw = texelFetch(taaHistTex, px + fsr3StateTileOff(currSide, dRes), 0).b;
        #else

            // Clear NewLocks for the sparse scatter from the next frame.
            ivec2 newLocksOff = fsr3NewLocksTileOff(dRes);
            float newLockRaw = max(texelFetch(taaHistTex, px + newLocksOff, 0).r, 0.0);
            imageStore(taaHistImg, px + newLocksOff, vec4(0.0));
        #endif
    #endif

    vec4 centerRaw = texelFetch(scratchTex, renderBase, 0);
    bool isHandPixel = (centerRaw.a < -0.5);

    #ifdef LUMI_SPATIAL_RESOLVE
    {
        vec3 hdr = spatialUpscale(renderBase, renderCenter, rRes, isHandPixel);
        if (any(isnan(hdr)) || any(isinf(hdr))) hdr = vec3(0.0);
        imageStore(taaHistImg, px + currHistOff, roundHalf(vec4(hdr, isHandPixel ? -2.0 : 0.0)));
        return;
    }
    #else

    if (isHandPixel) {
        vec3 hdr = spatialUpscale(renderBase, renderCenter, rRes, true);
        if (any(isnan(hdr)) || any(isinf(hdr))) hdr = vec3(0.0);
        imageStore(taaHistImg, px + currHistOff, roundHalf(vec4(hdr, -2.0)));
        return;
    }

    float exposure = fsr3Exposure(exposureTex);

    AccumulationPassCommonParams params;
    params.iPxHrPos = px;
    params.fHrUv = fHrUv;
    params.fLrUvJittered = fHrUv + jitterPx / vec2(rRes);

    ivec2 mvPos = clamp(ivec2(fHrUv * vec2(rRes)), ivec2(0), rRes - 1);
    vec4 guide = texelFetch(lightGuideTex, mvPos, 0);
    params.fMotionVector = guide.xy;
    params.f4KVelocity = fsr3Get4KVelocity(params.fMotionVector);
    params.fReprojectedHrUv = params.fHrUv + params.fMotionVector;
    params.bIsNewSample = !fsr3CanReproject(guide, params.fReprojectedHrUv);

    params.fLumaInstabilityFactor = fsr3SampleRectBilinear(diffuseWorkTex, fHrUv, fsr3LumaInstabTileOff(dRes), rRes).r;
    params.fFarthestDepthInMeters = fsr3SamplePyramid(diffuseWorkTex, params.fLrUvJittered,
                                                           fsr3ScMip0Off(dRes), fsr3ScMip0Size(rRes)).b;

    vec4 fDilatedReactiveMasks = fsr3SampleRectBilinear(diffuseWorkTex, params.fLrUvJittered, fsr3DilatedMasksTileOff(), rRes);
    params.fReactiveMask  = saturate(fDilatedReactiveMasks.r);
    params.fDisocclusion  = saturate(fDilatedReactiveMasks.g);
    params.fShadingChange = saturate(fDilatedReactiveMasks.b);
    params.fAccumulation  = saturate(fDilatedReactiveMasks.a);
    params.fAccumulation *= float(round(params.fAccumulation * 100.0) > 1.0);

    AccumulationPassData data;
    data.fUpsampledColor = vec3(0.0);
    data.fUpsampledWeight = 0.0;
    data.fHistoryColor = vec3(0.0);
    data.fHistoryWeight = 1.0;
    data.fLock = 0.0;
    data.fLockContributionThisFrame = 0.0;

    if (!params.bIsNewSample) {
        bool validTap = true;
        vec4 history;
        #ifdef LUMI_FSR_NATIVE_AA
            // At an integer reprojection only the center Lanczos coefficient is nonzero.
            bool integerReprojection = all(equal(params.fMotionVector, vec2(0.0)));
            if (integerReprojection) {
                history = texelFetch(taaHistTex, px + prevHistOff, 0);
                integerReprojection = fsr3ValidHistoryTap(history);
            }
            if (!integerReprojection)
        #endif
        {
            history = fsr3FetchHistoryBicubic(taaHistTex, params.fReprojectedHrUv, dRes, prevHistOff, validTap);
        }
        if (validTap) {
            data.fHistoryColor = rgbToYCoCg(min(max(history.rgb, vec3(0.0)) * exposure, vec3(1e20)));
            data.fLock = max(history.a, 0.0);
        } else {
            params.bIsNewSample = true;
        }
    }

    // The bilinear mask may include neighboring pixels with valid history.
    if (params.bIsNewSample) params.fAccumulation = 0.0;
    UpdateLockStatus(params, data, newLockRaw);
    ComputeBaseAccumulationWeight(params, data);
    ComputeUpsampledColorAndWeight(params, data, downscaleFactor, rRes, jitterPx, exposure);
    RectifyHistory(params, data);
    AccumulateColor(data);

    vec3 outHdr = max(data.fHistoryColor / exposure, vec3(0.0));
    if (any(isnan(outHdr)) || any(isinf(outHdr))) outHdr = vec3(0.0);

    imageStore(taaHistImg, px + currHistOff, roundHalf(vec4(outHdr, data.fLock)));
    #endif
}
