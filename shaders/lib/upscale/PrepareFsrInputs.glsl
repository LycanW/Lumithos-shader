
// Official AMD FidelityFX FSR 3.1.4 Pass 1: PrepareInputs (MIT).
// Reference: ffx_fsr3upscaler_prepare_inputs.h
// Runs at render resolution (renderRes).
// - Resolves colortex0 + translucent layers (colortex6/7/14 and depth in 8) + air volumetric fog / underwater fog & godrays -> scratchImg tile (0, 0).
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
#include "/fx/lib/CompositeDepth.glsl"
#include "/fx/lib/WaterVolume.glsl"
#include "/fx/lib/TerrainFog.glsl"

uniform sampler2D colortex6;
uniform sampler2D prevGuideTex;

layout(rgba16f) uniform writeonly image2D scratchImg;
layout(rgba32f) uniform writeonly image2D lightGuideImg;
#ifdef LUMI_FSR_PREPARE_DIRECT_HDR
layout(rgba16f) uniform writeonly image2D taaHistImg;
#endif

vec3 resolveSceneColor(ivec2 q, bool isHand, float frontDepth, float opaqueDepth,
                       out float transMask, out bool hasWorldTranslucent, out bool onlyLodWater) {
    transMask = 0.0;
    hasWorldTranslucent = false;
    onlyLodWater = false;
    vec3 bg = texelFetch(colortex0, q, 0).rgb;
    #if DEBUG_VIEW == 0
    vec3 L, T;
    readLayerRGB(texelFetch(colortex6, q, 0).rg, texelFetch(colortex7, q, 0).rg,
                 texelFetch(colortex14, q, 0).rg, L, T);
    bool nativeWater = texelFetch(colortex8, q, 0).a < 0.5;
    bool hasLodWater = false;
    #ifdef LOD_MOD_ACTIVE
        // DH/Voxy water draws before native translucency. A surviving native water fragment
        // owns this pixel; otherwise composite the LOD water behind foreground layers.
        if (!nativeWater) {
            vec4 lodWater = texelFetch(colortex3, q, 0);
            hasLodWater = lodWater.a > 0.0;
            onlyLodWater = hasLodWater && T == vec3(1.0) && L == vec3(0.0);
            L += T * lodWater.rgb;
            T *= texelFetch(colortex4, q, 0).rgb;
        }
    #endif
    bool isWaterPixel = (nativeWater) || hasLodWater;
    float tMin = minOf(T);
    float lMax = maxOf(L);
    bool hasTranslucent = (tMin < 0.9999 || lMax > 0.0);
    hasWorldTranslucent = hasTranslucent;

    vec2 uv = (vec2(q) + 0.5) * texelSize();
    vec3 unitViewRay = normalize(screenToView(vec3(uv, 0.5)));
    vec3 worldDir = normalize(mat3(gbufferModelViewInverse) * unitViewRay);
    #ifdef TERRAIN_FOG
        float farDist = maxVolumetricFogDistance();
    #else
        float farDist = deepWaterDistance;
    #endif
    float frontDist = sceneSkyDepth(frontDepth) ? farDist : min(length(screenToSceneView(uv, frontDepth)), farDist);
    float opaqueDist = sceneSkyDepth(opaqueDepth) ? farDist : min(length(screenToSceneView(uv, opaqueDepth)), farDist);

    if (isEyeInWater == 1) {
        if (maxOf(T) > 0.0) {
            // Attenuate the opaque ray even behind glass, particles or entities.
            // Water exit faces resolve both secondary rays and have zero remaining T.
            float d = texelFetch(depthtex1, q, 0).r;
            vec3 view;
            bool hit = d < 0.999999;
            if (hit) view = screenToView(vec3(uv, d));
            #ifdef LOD_MOD_ACTIVE
                else hit = distantViewAt(LOD_DEPTH_OPAQUE, q, view);
            #endif
            if (!hit) {
                view = unitViewRay * deepWaterDistance;
                bg = vec3(0.0);
            } else if (isHand && !hasTranslucent) {
                float vLen = length(view);
                if (vLen > 0.5) view *= 0.5 / vLen;
            }
            immerseWaterLayer(view, vec3(0.0), bg);
        }
        if (hasTranslucent) {
            bg = bg * T + L;
        }
        // Dedicated short-range underwater godrays (separate from air volumetric fog).
        if (!isHand || hasTranslucent) {
            bg += traceUnderwaterGodrays(gbufferModelViewInverse[3].xyz, worldDir, frontDist, q);
        }
    } else {
        #ifdef TERRAIN_FOG
            // Air behind non-water translucents (stained glass / particles), never inside water.
            if (isEyeInWater == 0 && !isWaterPixel && hasTranslucent && !isHand && frontDist < opaqueDist - 0.05) {
                applyVolumetricFog(bg, worldDir, frontDist, opaqueDist, q);
            }
        #endif
        if (hasTranslucent) {
            bg = bg * T + L;
        }
        #ifdef TERRAIN_FOG
            if (isEyeInWater == 0 && (!isHand || hasTranslucent)) {
                #ifdef HALF_RES_FRONT_FOG
                    applyFrontFog(bg, worldDir, frontDist, q, frontDepth, isWaterPixel, isHand);
                #else
                    applyVolumetricFog(bg, worldDir, 0.0, frontDist, q);
                #endif
            }
        #endif
    }

    if (hasTranslucent) {
        vec2 depth = texelFetch(colortex8, q, 0).rg;
        if (depth == vec2(0.0)) {
            transMask = clamp(1.0 - tMin, 0.25, 0.85);
        } else if (nativeWater) {
            float dist = linearizeDepth(unpackLayerDepth(depth));
            transMask = mix(0.35, 0.08, smoothstep(32.0, 128.0, dist));
        }
    }
    #endif
    bg = max(bg, vec3(0.0));
    if (any(isnan(bg)) || any(isinf(bg))) bg = vec3(0.0);
    return bg;
}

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

void prepareFsrInputs() {
    ivec2 px = ivec2(gl_GlobalInvocationID.xy);
    ivec2 rRes = renderRes();
    if (any(greaterThanEqual(px, rRes))) return;

    ivec2 dRes = displayRes();
    ivec2 rawMaskOff = fsr3RawMaskTileOff(dRes);

    float centerDepth = texelFetch(depthtex1, px, 0).r;
    float centerDepth0 = worldFrontDepth(px);
    float opaqueTemporalDepth = fsr3SceneDepth(px, centerDepth, true);

    bool centerHand = false;
    bool centerEntity = false;
    float centerRough = 1.0;
    float centerF0 = 0.0;
    vec3 centerGeoN = vec3(0.0, 1.0, 0.0);
    vec3 centerShadeN = vec3(0.0, 1.0, 0.0);

    if (centerDepth < 0.999999) {
        readGBufferSpecMask(px, centerRough, centerF0, centerHand);
        readGBufferFlags(px, centerHand, centerEntity);
        readGBufferNormals(px, centerGeoN, centerShadeN);
    }

    float transMask = 0.0;
    bool hasWorldTranslucent = false;
    bool onlyLodWater;
    vec3 currHdr = resolveSceneColor(px, centerHand, centerDepth0, opaqueTemporalDepth,
                                     transMask, hasWorldTranslucent, onlyLodWater);
    bool isTranslucent = (centerDepth0 < opaqueTemporalDepth - 1e-7) || hasWorldTranslucent;

    #ifdef LUMI_FSR_PREPARE_DIRECT_HDR
        // Native without AA: publish HDR directly for bloom, exposure and final.
        imageStore(taaHistImg, px + cameraHdrTileOffset(dRes),
                   roundHalf(vec4(currHdr, centerHand && !isTranslucent ? -2.0 : 0.0)));
        return;
    #endif

    float currLuma = fsr3RgbToLuma(currHdr);
    if (centerHand && !isTranslucent) {
        imageStore(scratchImg, px, roundHalf(vec4(currHdr, -1.0)));
        imageStore(scratchImg, px + rawMaskOff, vec4(0.0, 0.0, 0.0, 1.0));
        imageStore(lightGuideImg, px, vec4(0.0, 0.0, 1.0, 0.0));
        return;
    }

    #if !defined(TAA_ENABLED) || DEBUG_VIEW == 1 || defined(LUMI_FSR_PREPARE_DEBUG_OUTPUT)
        imageStore(scratchImg, px, roundHalf(vec4(currHdr, currLuma)));
        imageStore(scratchImg, px + rawMaskOff, vec4(0.0, 0.0, FSR3_FP16_MAX, 0.0));
        imageStore(lightGuideImg, px, vec4(0.0, 0.0, centerDepth0, 0.0));
        return;
    #endif

    // Official AMD FSR 3.1.4 FindDepthExtents (3x3 neighborhood, skipping first-person hand pixels).
    float nearestDepth = centerDepth0;
    ivec2 nearestCoord = px;
    float farthestDepth = centerDepth0;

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
        bool ordinaryTerrain = !sceneSkyDepth(nearestDepth) && !isTranslucent
            && !centerHand && !centerEntity && centerDepth < 0.999999
            && (centerRough >= 0.08 || !isLabPBRMetal(centerF0));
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
            if (!isTranslucent && !centerEntity && centerDepth < 0.999999 && abs(opaqueTemporalDepth - nearestDepth) < 0.002
                && centerRough < 0.08 && dot(centerShadeN, centerGeoN) > 0.998 && isLabPBRMetal(centerF0)) {
                vec3 centerView = screenToView(vec3(uv, centerDepth));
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
            if (!isTranslucent && centerDepth < 0.999999 && usesMirrorDirection(centerRough)) {
                int currSide = frameCounter & 1;
                if (reflectionPoseChanged(px + ivec2(currSide * rRes.x, rRes.y), frameCounter - 1)) {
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
        if (onlyLodWater && isEyeInWater == 0 && validMotion && !sceneSkyDepth(centerDepth0)) {
            float distant = smoothstep(64.0, 128.0, sceneViewDepth(centerDepth0));
            float stationary = 1.0 - smoothstep(0.1, 0.75, length(mv * vec2(rRes)));
            transMask = mix(transMask, min(transMask, 0.08), distant * stationary);
        }
    #endif
    float transCompMask = max(transMask, centerEntity ? 0.65 : 0.0);

    imageStore(scratchImg, px, roundHalf(vec4(currHdr, currLuma)));
    imageStore(scratchImg, px + rawMaskOff, roundHalf(vec4(reactiveMask, transCompMask, farthestDepthInMeters, prevHandOrMirrorFlag)));
    imageStore(lightGuideImg, px, motionGuide);
}
