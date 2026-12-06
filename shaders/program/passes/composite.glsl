
// Official AMD FidelityFX FSR 3.1.4 Pass 1: PrepareInputs (MIT).
// Reference: ffx_fsr3upscaler_prepare_inputs.h
// Runs at render resolution (renderRes).
// - Resolves colortex0 + translucent layers (colortex6/7/8) + underwater fog -> scratchImg tile (0, 0).
// - 3x3 FindDepthExtents (nearest + farthest depth, excluding first-person hand).
// - DilateMotionVector (official FSR 3.1 sign: mv = prevUV - currUV) -> lightGuideImg (rgba32f).
// - ReconstructPrevDepth via atomicMax into binding 7 SSBO.
// - Writes raw reactive / transparency-composition masks + farthestDepthInMeters -> scratchImg tile (1, 0).
layout(local_size_x = 8, local_size_y = 8) in;
#include "/lib/SurfaceCachePublish.glsl"
#include "/lib/FSR3.glsl"
#include "/lib/SkyShadow.glsl"
#include "/lib/Water.glsl"


uniform sampler2D colortex6;
uniform sampler2D colortex7;
uniform sampler2D colortex8;
uniform sampler2D colortex9;
uniform sampler2D prevGuideTex;
uniform ivec2 eyeBrightnessSmooth;

layout(rgba16f) uniform writeonly image2D scratchImg;
layout(rgba32f) uniform writeonly image2D lightGuideImg;

float worldFrontDepth(ivec2 px) {
    float depth = texelFetch(depthtex0, px, 0).r;
    bool handOverlay = texelFetch(colortex9, px, 0).a > 0.0;
    #ifdef DISTANT_HORIZONS
        bool nativeWater = texelFetch(colortex7, px, 0).a < 0.5;
    #else
        const bool nativeWater = false;
    #endif
    if (handOverlay || nativeWater) {
        vec2 worldDepth = texelFetch(colortex8, px, 0).ba;
        if (handOverlay) depth = texelFetch(depthtex1, px, 0).r;
        if (worldDepth != vec2(0.0)) depth = min(depth, (worldDepth.x + worldDepth.y) * (1.0 / 2048.0));
    }
    #ifdef DISTANT_HORIZONS
        if (nativeWater && depth < 0.999999) return extendedDepth(linearizeDepth(depth));
    #endif
    return fsr3SceneDepth(px, depth, false);
}

vec3 resolveSceneColor(ivec2 q, ivec2 res, vec3 uwLightDir, vec3 uwDirectCol, vec3 uwSkyUp,
                       out float transMask, out bool hasWorldTranslucent, out bool onlyLodWater) {
    transMask = 0.0;
    hasWorldTranslucent = false;
    onlyLodWater = false;
    vec3 bg = texelFetch(colortex0, q, 0).rgb;
    #if DEBUG_VIEW == 0
    vec4 nativeTransmission = texelFetch(colortex7, q, 0);
    vec3 T = nativeTransmission.rgb;
    vec3 L = texelFetch(colortex6, q, 0).rgb;
    #ifdef DISTANT_HORIZONS
        // DH draws before native translucency. A surviving native water fragment
        // owns this pixel; otherwise composite the LOD water behind foreground layers.
        if (nativeTransmission.a >= 0.5) {
            vec4 lodWater = texelFetch(colortex3, q, 0);
            onlyLodWater = lodWater.a > 0.0 && T == vec3(1.0) && L == vec3(0.0);
            L += T * lodWater.rgb;
            T *= texelFetch(colortex4, q, 0).rgb;
        }
    #endif
    float tMin = minOf(T);
    float lMax = maxOf(L);
    if (tMin < 0.9999 || lMax > 0.0) {
        hasWorldTranslucent = true;
        vec4 refr = texelFetch(colortex8, q, 0);
        vec2 off = refr.rg;
        bool hasRefract = dot(off, off) > 1e-10;
        bool hasSurfaceDepth = (refr.b != 0.0 || refr.a != 0.0);
        if (hasRefract) {
            ivec2 rq = clamp(q + ivec2(round(off * vec2(res))), ivec2(0), res - 1);
            float surfDepth = worldFrontDepth(q);
            if (fsr3SceneDepth(rq, texelFetch(depthtex1, rq, 0).r, true) > surfDepth && texelFetch(colortex7, rq, 0).r < 0.9999) {
                bg = texelFetch(colortex0, rq, 0).rgb;
            }
        }
        bg = bg * T + L;
        float opacity = saturate(1.0 - tMin);
        if (!hasSurfaceDepth) {
            transMask = clamp(opacity, 0.25, 0.85);
        } else if (hasRefract) {
            transMask = 0.45;
        }
    } else if (isEyeInWater == 1) {
        vec2 qUV = (vec2(q) + 0.5) * texelSize();
        float d1 = texelFetch(depthtex1, q, 0).r;
        vec3 worldDir;
        float waterDist;
        vec3 vp;
        bool hit = d1 < 0.999999;
        if (hit) vp = screenToView(vec3(qUV, d1));
        #ifdef DISTANT_HORIZONS
            else hit = distantViewAt(dhDepthTex1, q, vp);
        #endif
        if (hit) {
            waterDist = length(vp);
            worldDir = normalize(mat3(gbufferModelViewInverse) * vp);
        } else {
            worldDir = normalize(mat3(gbufferModelViewInverse) * screenToView(vec3(qUV, 1.0)));
            waterDist = 48.0;
        }
        vec3 Tvol, inscatter;
        float localSky = saturate(float(eyeBrightnessSmooth.y) / 240.0);
        evalWaterVolume(waterDist, worldDir, vec3(0.0, 1.0, 0.0), uwLightDir, uwDirectCol,
                        vec3(1.0), uwSkyUp * localSky, localSky, vec3(0.20, 0.55, 0.85), true, Tvol, inscatter);
        bg = bg * Tvol + inscatter;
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

    mv *= float(fsr3Get4KVelocity(mv) > reconMvThresh);

    vec2 uv = (vec2(px) + 0.5) / vec2(rRes);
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

    uint enc = fsr3EncodeDepth(nearestDepth);
    for (int i = 0; i < 4; ++i) {
        if (weights[i] > FSR3_RECON_DEPTH_BILINEAR_THRESH) {
            ivec2 storePos = basePos + offsets[i];
            if (fsr3IsOnScreen(storePos, rRes)) {
                atomicMax(fsr3ReconDepth.depthEnc[fsr3ReconDepthIndex(storePos, rRes)], enc);
            }
        }
    }
}

void main() {
    uint lanes = gl_NumWorkGroups.x * gl_NumWorkGroups.y * gl_WorkGroupSize.x * gl_WorkGroupSize.y;
    for (uint slot = scInvocationIndex(); slot < SC_TOTAL_SLOTS; slot += lanes) scResolveRequest(slot);
    ivec2 px = ivec2(gl_GlobalInvocationID.xy);
    ivec2 rRes = renderRes();
    if (any(greaterThanEqual(px, rRes))) return;

    ivec2 dRes = displayRes();
    ivec2 rawMaskOff = fsr3RawMaskTileOff(dRes);

    vec3 uwLightDir  = (isEyeInWater == 1) ? getShadowLightDir() : vec3(0.0, 1.0, 0.0);
    vec3 uwDirectCol = (isEyeInWater == 1) ? getDirectLightColor() : vec3(0.0);
    vec3 uwSkyUp     = (isEyeInWater == 1) ? evalSky(vec3(0.0, 1.0, 0.0), false) : vec3(0.0);

    float transMask = 0.0;
    bool hasWorldTranslucent = false;
    bool onlyLodWater;
    vec3 currHdr = resolveSceneColor(px, rRes, uwLightDir, uwDirectCol, uwSkyUp, transMask, hasWorldTranslucent, onlyLodWater);
    float currLuma = fsr3RgbToLuma(currHdr);

    float centerDepth = texelFetch(depthtex1, px, 0).r;
    float centerDepth0 = worldFrontDepth(px);
    float opaqueTemporalDepth = fsr3SceneDepth(px, centerDepth, true);
    bool isTranslucent = (centerDepth0 < opaqueTemporalDepth - 1e-7) || hasWorldTranslucent;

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

    if (centerHand && !isTranslucent) {
        imageStore(scratchImg, px, roundHalf(vec4(currHdr, -1.0)));
        imageStore(scratchImg, px + rawMaskOff, vec4(0.0, 0.0, 0.0, 1.0));
        imageStore(lightGuideImg, px, vec4(0.0, 0.0, 1.0, 0.0));
        return;
    }

    #if !defined(TAA_ENABLED) || DEBUG_VIEW == 1 || DEBUG_VIEW == 5 || DEBUG_VIEW == 6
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

    if (sceneSkyDepth(nearestDepth)) {
        vec3 skyDir = normalize(mat3(gbufferModelViewInverse) * screenToView(vec3(uv, 1.0)));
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

        vec2 prevAtRef = reprojectScreenUV(refUV, reprojTarget);
        if (prevAtRef.x >= 0.0) {
            mv = prevAtRef - refUV;
            validMotion = true;
        }
    }

    reconstructPrevDepth(px, rRes, nearestDepth, mv);

    float prevHandOrMirrorFlag = 0.0;
    vec2 prevUV = uv + mv;
    if (frameCounter > 1 && validMotion && fsr3IsUvInside(prevUV)) {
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
    #ifdef DISTANT_HORIZONS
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
    imageStore(lightGuideImg, px, vec4(mv.x, mv.y, nearestDepth, validMotion ? 1.0 : 0.0));
}
