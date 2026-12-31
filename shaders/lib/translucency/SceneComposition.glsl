#ifndef LUMI_SCENE_COMPOSITION_GLSL
#define LUMI_SCENE_COMPOSITION_GLSL

#include "/lib/translucency/CompositeSurface.glsl"
#include "/lib/translucency/WaterVolume.glsl"
#include "/lib/environment/TerrainFog.glsl"

uniform sampler2D colortex6;

// World layers and the participating medium resolve before reconstruction.
ResolvedScene resolveSceneColor(ivec2 q, CompositeSurface surface) {
    bool isHand = surface.hand;
    float frontDepth = surface.frontDepth;
    float opaqueDepth = surface.opaqueDepth;
    float transMask = 0.0;
    bool hasWorldTranslucent = false;
    bool onlyLodWater = false;
    vec4 background = texelFetch(colortex0, q, 0);
    vec3 bg = background.rgb;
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

    if (isEyeInWater == 1) {
        float frontDist = sceneSkyDepth(frontDepth) ? deepWaterDistance
                        : min(length(screenToSceneView(uv, frontDepth)), deepWaterDistance);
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
        #ifdef LUMI_AIR_PATH
            if (isEyeInWater == 0 && !isHand && maxOf(T) > 0.0) {
                bool sky = !isWaterPixel && sceneSkyDepth(opaqueDepth);
                float distanceBlocks = 0.0;
                if (nativeWater) {
                    distanceBlocks = texelFetch(colortex3, q, 0).r;
                }
                #ifdef LOD_MOD_ACTIVE
                    else if (hasLodWater) {
                        vec3 waterView;
                        if (distantViewAt(LOD_DEPTH_LIVE, q, waterView)) distanceBlocks = length(waterView);
                    }
                #endif
                else if (!sky) {
                    distanceBlocks = length(screenToSceneView(uv, opaqueDepth));
                }
                vec4 cloud = vec4(0.0, 0.0, 0.0, 1.0);
                #ifdef VOLUMETRIC_CLOUDS
                    if (background.a == 0.0) cloud = imageLoad(scratchImg, q);
                #endif
                AirPath air = airToDepth(q, distanceBlocks, sky, cloud, !isWaterPixel);
                bg = bg * air.T + air.L;
            }
        #endif
        if (hasTranslucent) bg = bg * T + L;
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
    bool translucent = (frontDepth < opaqueDepth - 1e-7) || hasWorldTranslucent;
    return ResolvedScene(bg, transMask, translucent, onlyLodWater);
}

#endif
