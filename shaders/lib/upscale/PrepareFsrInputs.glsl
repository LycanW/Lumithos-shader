#ifndef LUMI_PREPARE_FSR_INPUTS_GLSL
#define LUMI_PREPARE_FSR_INPUTS_GLSL

#include "/lib/core/Half.glsl"
// Official AMD FidelityFX FSR 3.1.4 Pass 1: PrepareInputs (MIT).
// Reference: ffx_fsr3upscaler_prepare_inputs.h
// Runs at render resolution (renderRes).
// - Takes the resolved HDR scene and its composition metadata from composite.
// - 3x3 FindDepthExtents (nearest + farthest depth, excluding first-person hand).
// - DilateMotionVector (official FSR 3.1 sign: mv = prevUV - currUV) -> lightGuideImg (rgba32f).
// - ReconstructPrevDepth via atomicMax into binding 7 SSBO.
// - Writes raw reactive / transparency-composition masks + farthestDepthInMeters -> scratchImg tile (1, 0).

#include "/lib/history/GuideLayout.glsl"
#include "/lib/camera/HdrLayout.glsl"
#include "/lib/frame/Projection.glsl"
#include "/lib/surface/GBuffer.glsl"
#include "/lib/surface/LabPBR.glsl"
#include "/lib/surface/SpecularResponse.glsl"

#include "/lib/core/Bilinear.glsl"
#include "/lib/upscale/FSR3.glsl"
#include "/lib/translucency/CompositeSurface.glsl"

uniform sampler2D prevGuideTex;

layout(rgba16f) uniform writeonly image2D scratchImg;
layout(rgba32f) uniform writeonly image2D lightGuideImg;
#ifdef LUMI_FSR_PREPARE_DIRECT_HDR
layout(rgba16f) uniform writeonly image2D taaHistImg;
#endif

// Official AMD FSR 3.1.4 ReconstructPrevDepth (ffx_fsr3upscaler_prepare_inputs.h).
void reconstructPrevDepth(ivec2 px, ivec2 rRes, float nearestDepth, vec2 mv) {
    float nearestDepthInMeters = min(sceneViewDepth(nearestDepth), FSR3_FP16_MAX);
    float reconMvThresh = fsr3ReconDepthMvPxThreshold(nearestDepthInMeters);

    bool moving = fsr3Get4KVelocity(mv) > reconMvThresh;
    #if defined(LUMI_FSR_NATIVE_AA)
        // The zero-motion footprint is exactly one pixel at native size.
        if (!moving && max(rRes.x, rRes.y) <= 4096) {
            uint encoded = fsr3EncodeDepth(nearestDepth);
            atomicMax(fsr3ReconDepth.depthEnc[fsr3ReconDepthIndex(px, rRes)], encoded);
            return;
        }
    #endif
    mv *= float(moving);

    vec2 uv = (vec2(px) + 0.5) / vec2(rRes);
    ivec2 basePos;
    vec4 weights = fsr3ReconDepthFootprint(uv, mv, rRes, basePos);

    uint enc = fsr3EncodeDepth(nearestDepth);
    for (int i = 0; i < 4; ++i) {
        if (weights[i] > FSR3_RECON_DEPTH_BILINEAR_THRESH) {
            ivec2 storePos = basePos + bilinearCorner(i);
            if (fsr3IsOnScreen(storePos, rRes)) {
                atomicMax(fsr3ReconDepth.depthEnc[fsr3ReconDepthIndex(storePos, rRes)], enc);
            }
        }
    }
}

void prepareFsrInputs(ivec2 px, ivec2 rRes, CompositeSurface surface, ResolvedScene scene) {
    ivec2 dRes = displayRes();
    ivec2 rawMaskOff = fsr3RawMaskTileOff(dRes);
    float transMask = scene.transmissionMask;
    #ifdef LUMI_FSR_PREPARE_DIRECT_HDR
        // Native without AA: publish HDR directly for bloom, exposure and final.
        imageStore(taaHistImg, px + cameraHdrTileOffset(dRes),
                   roundHalf(vec4(scene.hdr, surface.hand && !scene.translucent ? -2.0 : 0.0)));
        return;
    #endif

    float currLuma = fsr3RgbToLuma(scene.hdr);
    if (surface.hand && !scene.translucent) {
        imageStore(scratchImg, px, roundHalf(vec4(scene.hdr, -1.0)));
        imageStore(scratchImg, px + rawMaskOff, vec4(0.0, 0.0, 0.0, 1.0));
        imageStore(lightGuideImg, px, vec4(0.0, 0.0, 1.0, 0.0));
        return;
    }

    #if !defined(TAA_ENABLED) || DEBUG_VIEW == 1 || defined(LUMI_FSR_PREPARE_DEBUG_OUTPUT)
        imageStore(scratchImg, px, roundHalf(vec4(scene.hdr, currLuma)));
        imageStore(scratchImg, px + rawMaskOff, vec4(0.0, 0.0, FSR3_FP16_MAX, 0.0));
        imageStore(lightGuideImg, px, vec4(0.0, 0.0, surface.frontDepth, 0.0));
        return;
    #endif

    // Official AMD FSR 3.1.4 FindDepthExtents (3x3 neighborhood, skipping first-person hand pixels).
    float nearestDepth = surface.frontDepth;
    ivec2 nearestCoord = px;
    float farthestDepth = surface.frontDepth;

    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            if (x == 0 && y == 0) continue;
            ivec2 q = px + ivec2(x, y);
            if (!fsr3IsOnScreen(q, rRes)) continue;

            float qd1 = texelFetch(depthtex1, q, 0).r;
            bool qHand = false, qEntity = false;
            if (qd1 < 0.999999) {
                readGBufferFlags(q, qHand, qEntity);
            }
            if (qHand) continue;

            float qd0 = worldFrontDepth(q);
            farthestDepth = max(farthestDepth, qd0);
            if (qd0 < nearestDepth) {
                nearestDepth = qd0;
                nearestCoord = q;
            }
        }
    }

    // Official AMD FSR 3.1.4 DilateMotionVector (convention: mv = prevUV - currUV, so reprojectedUv = uv + mv).
    vec2 uv = (vec2(px) + 0.5) * texelSize();
    vec2 nearestUV = (vec2(nearestCoord) + 0.5) * texelSize();
    vec2 mv = vec2(0.0);
    bool validMotion = false;

    #ifdef LUMI_FSR_NATIVE_AA
        bool stationaryProjection = cameraVelocity == vec3(0.0)
            && gbufferModelView == gbufferPreviousModelView
            && gbufferProjection == gbufferPreviousProjection;
        // Without a change in camera or projection, unjittered terrain reprojection is the identity.
        bool ordinaryTerrain = !sceneSkyDepth(nearestDepth) && !scene.translucent
            && !surface.hand && !surface.entity && surface.nativeDepth < 0.999999
            && (surface.roughness >= 0.08 || !isLabPBRMetal(surface.f0));
        // The original right-eye transform also rejects projected positions beyond the left edge.
        bool interior = all(greaterThanEqual(nearestCoord, ivec2(1)))
                     && all(lessThan(nearestCoord, rRes - 1));
        if (stationaryProjection && ordinaryTerrain && interior) {
            validMotion = true;
        } else
    #endif
    if (sceneSkyDepth(nearestDepth)) {
        vec3 skyDir = screenSkyDirection(uv);
        vec4 currClip = gbufferProjection * vec4(mat3(gbufferModelView) * skyDir, 1.0);
        vec4 prevClip = gbufferPreviousProjection * vec4(mat3(gbufferPreviousModelView) * skyDir, 1.0);
        if (currClip.w > 0.0 && prevClip.w > 0.0) {
            vec2 currUnjit = (currClip.xy / currClip.w) * 0.5 + 0.5;
            vec2 prevUnjit = (prevClip.xy / prevClip.w) * 0.5 + 0.5;
            mv = prevUnjit - currUnjit;
            validMotion = true;
        }
    } else {
        vec3 reprojTarget = viewToWorld(screenToSceneView(nearestUV, nearestDepth));
        vec2 refUV = nearestUV;

        #ifdef SPECULAR_REFLECTIONS
            // Metal-only planar mirror virtual reflection reprojection.
            if (!scene.translucent && !surface.entity && surface.nativeDepth < 0.999999 && abs(surface.opaqueDepth - nearestDepth) < 0.002
                && surface.roughness < 0.08 && dot(surface.shadeNormal, surface.geoNormal) > 0.998 && isLabPBRMetal(surface.f0)) {
                vec3 centerView = screenToView(vec3(uv, surface.nativeDepth));
                vec3 centerWorld = viewToWorld(centerView);
                float hitDist = texelFetch(colortex4, px, 0).a;
                if (hitDist > 0.05 && hitDist < 256.0) {
                    vec3 eyeRayDir = normalize(mat3(gbufferModelViewInverse) * centerView);
                    reprojTarget = centerWorld + eyeRayDir * hitDist;
                    refUV = uv;
                }
            }
        #endif

        vec2 prevAtRef = reprojectScreenUV(refUV, reprojTarget);
        if (prevAtRef.x >= 0.0) {
            mv = prevAtRef - refUV;
            validMotion = true;
        }
    }

    vec4 motionGuide = vec4(mv, nearestDepth, float(validMotion));
    if (validMotion) reconstructPrevDepth(px, rRes, nearestDepth, mv);

    float prevHandOrMirrorFlag = 0.0;
    vec2 prevUV = uv + mv;
    if (fsr3CanReproject(motionGuide, prevUV)) {
        ivec2 prevGuidePx = clamp(ivec2(prevUV * vec2(rRes)), ivec2(0), rRes - 1);
        if (texelFetch(prevGuideTex, prevGuidePx + prevGuideOffset(frameCounter - 1), 0).w < 0.0) {
            prevHandOrMirrorFlag = 1.0;
        }
        #ifdef ENTITY_REFLECTION_HISTORY
            if (!scene.translucent && surface.nativeDepth < 0.999999 && usesMirrorDirection(surface.roughness)) {
                if (reflectionPoseChanged(glossHistoryTex, px, frameCounter)) {
                    prevHandOrMirrorFlag = 1.0;
                }
            }
        #endif
    }

    float farthestDepthInMeters = min(sceneViewDepth(farthestDepth), FSR3_FP16_MAX);
    float reactiveMask = 0.0;
    #ifdef LOD_MOD_ACTIVE
        // Deep water can be almost opaque yet its distant reflection is stable.
        // Let TAA accumulate the subpixel shore while the receiver is stationary.
        if (scene.onlyLodWater && isEyeInWater == 0 && validMotion && !sceneSkyDepth(surface.frontDepth)) {
            float distant = smoothstep(64.0, 128.0, sceneViewDepth(surface.frontDepth));
            float stationary = 1.0 - smoothstep(0.1, 0.75, length(mv * vec2(rRes)));
            transMask = mix(transMask, min(transMask, 0.08), distant * stationary);
        }
    #endif
    float transCompMask = max(transMask, surface.entity ? 0.65 : 0.0);

    imageStore(scratchImg, px, roundHalf(vec4(scene.hdr, currLuma)));
    imageStore(scratchImg, px + rawMaskOff, roundHalf(vec4(reactiveMask, transCompMask, farthestDepthInMeters, prevHandOrMirrorFlag)));
    imageStore(lightGuideImg, px, motionGuide);
}

#endif
