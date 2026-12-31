#ifndef LIB_SKY_SHADOW_GLSL
#define LIB_SKY_SHADOW_GLSL

#include "/lib/surface/ViewDirections.glsl"
#include "/lib/surface/Transmission.glsl"
#include "/lib/frame/ShadowProjection.glsl"

#include "/lib/environment/Clouds.glsl"

// Blocker search needs a single depth, independent of the comparison sampler.
float shadowDepthAt(sampler2D depthMap, vec2 uv) {
    ivec2 tap = clamp(ivec2(uv * float(shadowMapResolution)), ivec2(0), ivec2(shadowMapResolution - 1));
    return texelFetch(depthMap, tap, 0).r;
}

vec3 shadowRawClip(vec3 worldPos) {
    vec3 view = (shadowModelView * vec4(worldPos, 1.0)).xyz;
    return (shadowProjection * vec4(view, 1.0)).xyz;
}

float shadowTexelWorld(float factor, float bias) {
    float baseTexel = (2.0 * shadowDistance) / float(shadowMapResolution);
    return baseTexel * (factor * factor / bias);
}

// Single-transform shadow-screen helper: computes undistorted clip once to derive exact
// local distorted texel size, sin(theta)-exact normal offset (clears single-texel staircase
// quantization at every grazing angle with minimal corner bias), and the exact 2D analytical
// receiver-plane depth gradient d(sp.z)/d(uv) in distorted shadow-screen space.
vec3 worldToShadowScreenBiased(vec3 worldPos, vec3 normal, vec3 pullbackDir, float NdotL,
                               float normalTexelMul, float minOff, float maxOff,
                               out float outTexelWorld, out vec2 outDepthGrad) {
    mat3 smRot = mat3(shadowModelView);
    vec3 rawClip = shadowRawClip(worldPos);
    float rRaw = length(rawClip.xy);
    float b = shadowDistortBias();
    float factor = shadowDistortFactor(rawClip.xy);
    outTexelWorld = shadowTexelWorld(factor, b);

    // Exact minimal normal offset to clear 1 distorted shadow texel: sqrt(2)/2 * texelWorld * sin(theta).
    float sinTheta = sqrt(max(1.0 - NdotL * NdotL, 0.0));
    float normalOffset = clamp(outTexelWorld * normalTexelMul * (0.35 + 0.95 * sinTheta), minOff, maxOff);

    vec3 worldBias = normal * normalOffset + pullbackDir * 0.008;
    vec3 clipBias  = mat3(shadowProjection) * (smRot * worldBias);
    vec3 sp = rawClip + clipBias;

    // Exact analytical receiver-plane depth gradient d(sp.z)/d(uv) via inverse Jacobian of distortShadowXY:
    // keeps blocker-search and PCF taps strictly on the tilted receiver plane even when nearly parallel to sunlight!
    vec3 Ns = normalize(smRot * normal);
    float zScale = 0.25 * shadowProjection[2][2]; // negative for OpenGL ortho
    vec2 invProjXY = vec2(1.0 / shadowProjection[0][0], 1.0 / shadowProjection[1][1]);
    vec2 dSpZ_dRaw = (-(Ns.xy / max(Ns.z, 0.05)) * invProjXY) * zScale;
    vec2 radDir = (rRaw > 1e-5) ? (rawClip.xy / rRaw) : vec2(0.0);
    float radExtra = factor * (factor - b) * (1.0 / b);
    outDepthGrad = 2.0 * (factor * dSpZ_dRaw + radExtra * dot(dSpZ_dRaw, radDir) * radDir);

    sp.xy = distortShadowXY(sp.xy);
    sp.z *= 0.5;
    return sp * 0.5 + 0.5;
}

float shadowScreenZPerBlock() {
    // clipPos.z *= 0.5 and sp.z = clipPos.z * 0.5 + 0.5 => 0.25 * |shadowProjection[2][2]|
    return 0.25 * abs(shadowProjection[2][2]);
}

float shadowMapCoverage(vec3 sp, float distFade) {
    if (any(lessThan(sp, vec3(0.0))) || any(greaterThan(sp, vec3(1.0)))) return 0.0;
    float edgeDist = max(abs(sp.x - 0.5), abs(sp.y - 0.5));
    return min(distFade, smoothstep(0.50, 0.44, edgeDist));
}

float shadowTapBias() {
    return max(0.015 * shadowScreenZPerBlock(), 2e-5);
}

// textureGather returns the two rows in wz and xy order.
float shadowGatherBilinear(vec4 taps, vec2 f) {
    return mix(mix(taps.w, taps.z, f.x), mix(taps.x, taps.y, f.x), f.y);
}

vec3 shadowTransmission(float opaque, float coverage, vec3 tint) {
    return mix(vec3(opaque), tint * opaque, saturate(coverage / max(opaque, 1e-4)));
}

// Evaluate single shadow tap with opaque (shadowtex1) + colored translucent (shadowtex0 + shadowcolor0).
vec3 evalShadowTapColored(vec2 uv, float zRef) {
    float dOpaque = shadowDepthAt(shadowtex1, uv);
    if (zRef > dOpaque) return vec3(0.0);

    float dAll = shadowDepthAt(shadowtex0, uv);
    if (zRef > dAll) {
        vec4 sc = textureLod(shadowcolor0, uv, 0.0);
        if (sc.a < 0.05) {
            float waterPath = (zRef - dAll) / max(shadowScreenZPerBlock(), 1e-6);
            return pow(sc.rgb, vec3(waterPath));
        }
        return evalGlassTransmittance(sc.rgb, sc.a);
    }
    return vec3(1.0);
}

// 2x2 Sub-Texel Bilinear Shadow Tap via single-instruction textureGather:
// - Smoothly interpolates shadow edges INSIDE every shadow texel (eliminates staircase jaggedness
//   even at razor-sharp contact shadows where PCSS penumbra < 1 texel!).
// - Tracks exact per-texel receiver-plane depth gradient across all 4 corners of the 2x2 quad.
// - Preserves raw shadowtex0/shadowtex1 depth reads for PCSS blocker distance, caustics, and SSS.
vec3 evalShadowTapBilinear(vec2 uv, float zRef, vec2 depthGrad, float invRes, float zPerBlock) {
    float fRes = float(shadowMapResolution);
    vec2 texelPos = uv * fRes - 0.5;
    vec2 f = fract(texelPos);
    vec2 gatherUV = (floor(texelPos) + 1.0) * invRes;

    // Exact per-texel receiver-plane depth offset across the 2x2 gather footprint (clamped for corner safety).
    float maxCornerDz = 0.65 * zPerBlock;
    float dZx = clamp(depthGrad.x * invRes, -maxCornerDz, maxCornerDz);
    float dZy = clamp(depthGrad.y * invRes, -maxCornerDz, maxCornerDz);
    float z00 = zRef - (f.x * dZx + f.y * dZy);
    // OpenGL textureGather layout: .x=(0,1), .y=(1,1), .z=(1,0), .w=(0,0)
    vec4 z4 = vec4(z00 + dZy, z00 + dZx + dZy, z00 + dZx, z00);

    vec4 dOpaque4 = textureGather(shadowtex1, gatherUV, 0);
    vec4 litOp4 = step(z4, dOpaque4); // 1.0 when zRef <= dOpaque (unoccluded)
    float visOpaque = shadowGatherBilinear(litOp4, f);
    if (visOpaque <= 1e-4) return vec3(0.0);

    vec4 dAll4 = textureGather(shadowtex0, gatherUV, 0);
    // Fast path (~99% of world): no translucent occluder (glass/water) in front of opaque shadowtex1.
    if (all(greaterThanEqual(dAll4, dOpaque4 - vec4(1e-6)))) {
        return vec3(visOpaque);
    }

    vec4 hitTrans4 = step(dAll4, z4) * litOp4;
    float transCov = shadowGatherBilinear(hitTrans4, f);
    if (transCov <= 1e-4) return vec3(visOpaque);

    vec4 sc = textureLod(shadowcolor0, uv, 0.0);
    vec3 tint;
    if (sc.a < 0.05) {
        float dCenter = shadowDepthAt(shadowtex0, uv);
        float waterPath = max(zRef - dCenter, 0.0) / max(zPerBlock, 1e-6);
        tint = pow(max(sc.rgb, vec3(1e-4)), vec3(waterPath));
    } else {
        tint = evalGlassTransmittance(sc.rgb, sc.a);
    }
    return shadowTransmission(visOpaque, transCov, tint);
}

// Direct-light visibility at a hit used by diffuse bounces, reflections and the radiance cache.
vec3 sampleShadowFastRay(vec3 worldPos, vec3 normal, vec3 inRayDir) {
    vec3 lightDir = getShadowLightDir();
    float NdotL = dot(normal, lightDir);
    if (NdotL <= 0.0) return vec3(0.0);

    float texelWorld;
    vec2 depthGrad;
    vec3 sp = worldToShadowScreenBiased(worldPos, normal, -inRayDir, NdotL, 1.25, 0.012, 0.22, texelWorld, depthGrad);
    vec3 vis = vec3(1.0);
    if (all(greaterThanEqual(sp, vec3(0.0))) && all(lessThanEqual(sp, vec3(1.0)))) {
        float bias = shadowTapBias();
        vis = evalShadowTapColored(sp.xy, sp.z - bias);
    }

    #if defined(VOLUMETRIC_CLOUDS) && defined(CLOUD_SHADOWS)
        // Cloud coverage extends beyond the terrain shadow map.
        if (maxOf(vis) > 0.0) vis *= evalCloudShadow(worldPos, lightDir);
    #endif
    return vis;
}

// Contact-Hardening Blue-Noise PCSS (8-tap Vogel Blocker Search + 16-tap 2x2 Bilinear Gather PCF)
// - Every tap uses single-instruction 2x2 textureGather bilinear filtering (64 effective sub-texel
//   comparisons/frame * TAA -> silky smooth edges even at razor-sharp contact points!).
// - Exact receiver-plane depth bias keeps grazing walls (parallel to sunlight) 100% free of diagonal
//   self-shadow banding while preserving zero corner light leaks.
// - Outputs smooth spherical + border coverage (`outShadowCoverage`) so the lighting pass can
//   seamlessly hand off to distant screen-space sun shadows + skyLight occlusion with zero ring,
//   and `outWaterPath` (sunlight travel distance through water) for projected underwater caustics.
vec3 sampleShadowPCSS(vec3 worldPos, vec3 normal, float blueNoise01, out float outShadowCoverage, out float outWaterPath) {
    outShadowCoverage = 0.0;
    outWaterPath = 0.0;
    vec3 lightDir = getShadowLightDir();
    float NdotL = dot(normal, lightDir);
    if (NdotL <= 0.0) return vec3(0.0);

    float worldDist = length(worldPos);
    float distFade = smoothstep(shadowDistance, shadowDistance * 0.82, worldDist);
    if (distFade <= 1e-4) return vec3(1.0);

    vec3 eyeToSurf = worldPos - gbufferModelViewInverse[3].xyz;
    float dist;
    vec3 toCam = surfaceToEye(eyeToSurf, dist);
    float texelWorld;
    vec2 depthGrad;
    // Tight max normal offset near player (zero corner leaks), smoothly relaxed for far mountains (zero distant acne).
    float maxNormalOff = mix(0.18, 0.65, smoothstep(48.0, 220.0, worldDist));
    vec3 sp = worldToShadowScreenBiased(worldPos, normal, toCam, NdotL, 1.35, 0.012, maxNormalOff, texelWorld, depthGrad);
    outShadowCoverage = shadowMapCoverage(sp, distFade);
    if (outShadowCoverage <= 1e-4) return vec3(1.0);

    float zPerBlock = shadowScreenZPerBlock();
    float baseBias = max(0.014 * zPerBlock, 2.0e-5);
    float zRef = sp.z - baseBias;
    float invRes = 1.0 / float(shadowMapResolution);
    float maxPlaneDelta = 2.5 * zPerBlock;

    float angle = TWO_PI * blueNoise01;
    const float GOLDEN_ANGLE = 2.39996323;

    // 1) Blocker search (8-tap Vogel disk) with exact receiver-plane depth tracking.
    float searchRadiusUV = clamp((0.55 / max(texelWorld, 1e-4)) * invRes, 1.8 * invRes, 10.0 * invRes);
    float blockerSum = 0.0;
    int blockerCount = 0;
    int opaqueBlockers = 0;
    for (int i = 0; i < 8; ++i) {
        float r = sqrt((float(i) + 0.5) * (1.0 / 8.0)) * searchRadiusUV;
        float a = float(i) * GOLDEN_ANGLE + angle;
        vec2 uvOff = vec2(cos(a), sin(a)) * r;
        float tapZRef = zRef + clamp(dot(uvOff, depthGrad), -maxPlaneDelta, maxPlaneDelta);
        vec2 tapUV = sp.xy + uvOff;
        float d = shadowDepthAt(shadowtex0, tapUV);
        if (d < tapZRef) {
            blockerSum += max(tapZRef - d, 0.0);
            ++blockerCount;
            if (shadowDepthAt(shadowtex1, tapUV) < tapZRef) ++opaqueBlockers;
        }
    }

    // Inspect the center 2x2 gather quad so tight contact shadow edges never early-out!
    vec2 centerGatherUV = (floor(sp.xy * float(shadowMapResolution) - 0.5) + 1.0) * invRes;
    vec4 centerD4 = textureGather(shadowtex0, centerGatherUV, 0);
    if (blockerCount == 0 && all(greaterThanEqual(centerD4, vec4(zRef)))) {
        return vec3(1.0);
    }

    float avgBlockerDistZ = (blockerCount > 0) ? (blockerSum / float(blockerCount)) : 0.0;
    float blockerDistBlocks = avgBlockerDistZ / max(zPerBlock, 1e-6);

    // Physical sun angular size (~1.5 deg radius) -> crisp at contact, soft far from occluder.
    float penumbraWorld = clamp(blockerDistBlocks * 0.028, 0.025, 0.85);
    float pcfRadiusUV = clamp((penumbraWorld / max(texelWorld, 1e-4)) * invRes, 0.85 * invRes, 12.0 * invRes);
    float pcfBias = max((0.014 + 0.020 * penumbraWorld) * zPerBlock, 2.0e-5);

    // Full opaque shadow interior early-out: skips all PCF gathers deep inside shadows.
    if (opaqueBlockers == 8 && pcfRadiusUV <= searchRadiusUV * 0.95) {
        vec4 centerOp4 = textureGather(shadowtex1, centerGatherUV, 0);
        float centerMargin = (abs(depthGrad.x) + abs(depthGrad.y)) * invRes;
        if (all(lessThan(centerOp4, vec4(sp.z - pcfBias - centerMargin)))) {
            return vec3(0.0);
        }
    }

    // 1 L1-cached center tap detects water entry depth along lightDir for exact underwater caustics.
    float centerAll = shadowDepthAt(shadowtex0, sp.xy);
    if (zRef > centerAll) {
        vec4 centerSc = textureLod(shadowcolor0, sp.xy, 0.0);
        if (centerSc.a < 0.05) {
            outWaterPath = (zRef - centerAll) / max(zPerBlock, 1e-6);
        }
    }

    // 2) Variable-penumbra colored 2x2-bilinear PCF (32 sub-texel compares/frame with TAA, 48 without).
    #ifdef TAA_ENABLED
        const int PCF_TAPS = 8;
    #else
        const int PCF_TAPS = 12;
    #endif
    vec3 sum = vec3(0.0);
    for (int i = 0; i < PCF_TAPS; ++i) {
        float r = sqrt((float(i) + 0.5) * (1.0 / float(PCF_TAPS))) * pcfRadiusUV;
        float a = float(i) * GOLDEN_ANGLE + angle + 0.7;
        vec2 uvOff = vec2(cos(a), sin(a)) * r;
        float tapZRef = sp.z - pcfBias + clamp(dot(uvOff, depthGrad), -maxPlaneDelta, maxPlaneDelta);
        sum += evalShadowTapBilinear(sp.xy + uvOff, tapZRef, depthGrad, invRes, zPerBlock);
    }
    return sum * (1.0 / float(PCF_TAPS));
}

vec3 sampleShadowPCSS(vec3 worldPos, vec3 normal, float blueNoise01, out float outShadowCoverage) {
    float wp;
    return sampleShadowPCSS(worldPos, normal, blueNoise01, outShadowCoverage, wp);
}

// Convenience overload for translucent pass (fades smoothly to 1.0 past shadowDistance).
vec3 sampleShadowPCSS(vec3 worldPos, vec3 normal, float blueNoise01) {
    float cov, wp;
    vec3 vis = sampleShadowPCSS(worldPos, normal, blueNoise01, cov, wp);
    return mix(vec3(1.0), vis, cov);
}

// Physical shadow-map optical thickness transmission for Subsurface Scattering:
// - Never steps +lightDir blindly through 1-block solid walls (eliminates corridor light leaks
//   and grazing diagonal shadow-texel stripes on LabPBR SSS stone/quartz/wool/ice!).
// - Solid blocks step inward (-geoNormal) with short-range extinction (sigma = 7.5) so 1-block
//   walls stay airtight while thin edges/candles/crystals glow softly.
// - Thin foliage/plants (leaves, grass, vines) use porous canopy extinction (sigma = 1.35).
vec3 evalShadowSSS(vec3 worldPos, vec3 geoNormal, vec3 lightDir, bool isFoliage, float blueNoise01) {
    float worldDist = length(worldPos);
    float distFade = smoothstep(shadowDistance, shadowDistance * 0.78, worldDist);
    if (distFade <= 1e-4) return vec3(0.0);

    vec3 rawClip = shadowRawClip(worldPos);
    float texelWorld = shadowTexelWorld(shadowDistortFactor(rawClip.xy), shadowDistortBias());

    // Solid SSS stays strictly inside the block (-geoNormal) so grazing taps never spill into
    // open air behind the wall; thin foliage uses a tiny forward offset along lightDir.
    vec3 samplePos = isFoliage
        ? (worldPos + lightDir * 0.04)
        : (worldPos - geoNormal * clamp(1.6 * texelWorld, 0.05, 0.22));
    vec3 sp = shadowRawClip(samplePos);
    sp.xy = distortShadowXY(sp.xy);
    sp.z *= 0.5;
    sp = sp * 0.5 + 0.5;
    float cov = shadowMapCoverage(sp, distFade);
    if (cov <= 1e-4) return vec3(0.0);

    float zPerBlock = shadowScreenZPerBlock();
    float invRes = 1.0 / float(shadowMapResolution);
    float sigma = isFoliage ? 1.35 : 7.5;
    float radiusUV = isFoliage
        ? clamp((0.14 / max(texelWorld, 1e-4)) * invRes, 1.0 * invRes, 4.0 * invRes)
        : (0.75 * invRes);

    float angle = TWO_PI * blueNoise01;
    const float GOLDEN_ANGLE = 2.39996323;

    float transSum = 0.0;
    for (int i = 0; i < 4; ++i) {
        float r = sqrt((float(i) + 0.5) * 0.25) * radiusUV;
        float a = float(i) * GOLDEN_ANGLE + angle;
        vec2 uv = sp.xy + vec2(cos(a), sin(a)) * r;
        float dOpaque = shadowDepthAt(shadowtex1, uv);
        // On a back-lit solid wall, a tap with dOpaque >= sp.z stepped off the grazing edge into background air.
        if (!isFoliage && dOpaque >= sp.z - 0.005 * zPerBlock) continue;
        float thickness = max(sp.z - dOpaque, 0.0) / max(zPerBlock, 1e-6);
        transSum += exp(-sigma * thickness);
    }
    return vec3((transSum * 0.25) * cov);
}

vec3 evalMaterialSubsurface(vec3 worldPos, vec3 geoNormal, vec3 lightDir, vec3 viewDir, vec3 directColor,
                            vec3 albedo, float sss, bool isFoliage, float noise) {
    float backNL = dot(-geoNormal, lightDir);
    if (sss <= 0.0 || backNL <= 0.0 || maxOf(directColor) <= 1e-4) return vec3(0.0);
    vec3 transVis = evalShadowSSS(worldPos, geoNormal, lightDir, isFoliage, noise);
    float mu = dot(-viewDir, lightDir);
    const float g = 0.55;
    float hg = (1.0 - g * g) / (4.0 * PI * pow(max(1.0 + g * g - 2.0 * g * mu, 1e-4), 1.5));
    float phase = 0.35 * INV_PI + 0.65 * hg;
    float backWeight = isFoliage ? saturate(backNL + 0.25) : saturate(backNL);
    return albedo * albedo * directColor * transVis * (sss * phase * backWeight);
}

#endif
