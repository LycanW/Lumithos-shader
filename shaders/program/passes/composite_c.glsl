
// Official AMD FidelityFX FSR 3.1.4 Pass 4: LumaInstability (MIT).
// Reference: ffx_fsr3upscaler_luma_instability.h
// Runs at render resolution (renderRes).
// - Tracks 4-frame un-exposed linear LumaHistory in taaHistImg tile (currSide, 1).
// - Computes scale-invariant MinDividedByMax LumaInstabilityFactor -> diffuseWorkImg tile (0, 1).
// - Clears ReconstructedPrevDepth SSBO to 0u (far plane = 1.0) for the next frame.
#include "/program/IrisBindings.glsl"
#include "/lib/core/Half.glsl"
#include "/lib/frame/Projection.glsl"
#include "/lib/upscale/FSR3.glsl"

layout(local_size_x = 8, local_size_y = 8) in;

uniform sampler2D scratchTex;
uniform sampler2D lightGuideTex;
uniform sampler2D diffuseWorkTex;
uniform sampler2D taaHistTex;
uniform sampler2D exposureTex;

layout(rgba16f) uniform writeonly image2D taaHistImg;
layout(rgba16f) uniform writeonly image2D diffuseWorkImg;

void main() {
    ivec2 px = ivec2(gl_GlobalInvocationID.xy);
    ivec2 rRes = renderRes();
    if (any(greaterThanEqual(px, rRes))) return;

    // Clear ReconstructedPrevDepth SSBO entry for next frame's PrepareInputs atomicMax.
    fsr3ReconDepth.depthEnc[fsr3ReconDepthIndex(px, rRes)] = 0u;

    ivec2 dRes = displayRes();
    int currSide = frameCounter & 1;
    int prevSide = currSide ^ 1;
    ivec2 currLumaHistOff = fsr3LumaHistTileOff(currSide, dRes);
    ivec2 prevLumaHistOff = fsr3LumaHistTileOff(prevSide, dRes);
    ivec2 lumaInstabOff = fsr3LumaInstabTileOff(dRes);

    vec4 fLumaHistory = vec4(0.0);
    float fLumaInstabilityFactor = 0.0;

    if (texelFetch(scratchTex, px, 0).a < -0.5) {
        imageStore(taaHistImg, px + currLumaHistOff, vec4(0.0));
        imageStore(diffuseWorkImg, px + lumaInstabOff, vec4(0.0));
        return;
    }

    vec4 guide = texelFetch(lightGuideTex, px, 0);
    vec2 fDilatedMotionVector = guide.xy;
    vec2 fUv = (vec2(px) + 0.5) / vec2(rRes);
    vec2 fUvCurrFrameJittered = fUv + currentTaaJitterPx() / vec2(rRes);
    vec2 fUvPrevFrameJittered = fUv + prevTaaJitterPx() / vec2(rRes);
    vec2 fReprojectedUv = fUvPrevFrameJittered + fDilatedMotionVector;

    if (fsr3CanReproject(guide, fReprojectedUv)) {
        vec4 fDilatedReactiveMasks = fsr3SampleRectBilinear(diffuseWorkTex, fUvCurrFrameJittered, fsr3DilatedMasksTileOff(), rRes);
        float fReactiveMask  = saturate(fDilatedReactiveMasks.r);
        float fDisocclusion  = saturate(fDilatedReactiveMasks.g);
        float fShadingChange = saturate(fDilatedReactiveMasks.b);
        float fAccumulation  = saturate(fDilatedReactiveMasks.a);

        if (fAccumulation > 0.9) {
            float exposure = fsr3Exposure(exposureTex);
            float fCurrentFrameLuma = max(fsr3SampleRectBilinear(scratchTex, fUvCurrFrameJittered, ivec2(0), rRes).a, 0.0) * exposure;
            fLumaHistory = max(fsr3SampleRectBilinear(taaHistTex, fReprojectedUv, prevLumaHistOff, rRes), vec4(0.0)) * exposure;

            // Official AMD FSR 3.1.4 ComputeLumaInstabilityFactor.
            float fLumaInstability = 0.0;
            float fDiffs0 = fCurrentFrameLuma - fLumaHistory.x;
            float fSimilarity0 = fsr3MinDividedByMax(fCurrentFrameLuma, fLumaHistory.x, 1.0);
            float fMaxSimilarity = fSimilarity0;

            if (fSimilarity0 < 1.0) {
                float prevHist[3] = float[3](fLumaHistory.y, fLumaHistory.z, fLumaHistory.w);
                for (int i = 0; i < 3; ++i) {
                    float fDiffs1 = fCurrentFrameLuma - prevHist[i];
                    float fSimilarity1 = fsr3MinDividedByMax(fCurrentFrameLuma, prevHist[i]);
                    if (sign(fDiffs0) == sign(fDiffs1)) {
                        fMaxSimilarity = max(fMaxSimilarity, fSimilarity1);
                    }
                }
                fLumaInstability = float(fMaxSimilarity > fSimilarity0);
            }

            // Shift history and un-expose for storage.
            fLumaHistory = vec4(fCurrentFrameLuma, fLumaHistory.x, fLumaHistory.y, fLumaHistory.z) / exposure;
            fLumaInstabilityFactor = fLumaInstability * float(fLumaHistory.w != 0.0);

            float fVelocityWeight = 1.0 - saturate(fsr3Get4KVelocity(fDilatedMotionVector) / 20.0);
            fLumaInstabilityFactor *= fVelocityWeight * (1.0 - fDisocclusion) * (1.0 - fReactiveMask) * (1.0 - fShadingChange);
        }
    }

    imageStore(taaHistImg, px + currLumaHistOff, roundHalf(fLumaHistory));
    imageStore(diffuseWorkImg, px + lumaInstabOff, roundHalf(vec4(fLumaInstabilityFactor, 0.0, 0.0, 0.0)));
}
