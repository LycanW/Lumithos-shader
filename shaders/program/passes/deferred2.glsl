#define LUMI_READONLY_REFLECTION_GEOMETRY
#define LUMI_OPAQUE_TERRAIN_TRACE
#define STAGE_OPAQUE_SPECULAR

// Pass: Specular Reflection (one path sample, configurable bounce limit)
#define LUMI_SPECULAR_NEE
#define LUMI_TRACE_ENTITIES
#define LUMI_TRACE_VISIBILITY
#include "/program/IrisBindings.glsl"
#include "/lib/core/Color.glsl"
#include "/lib/surface/ViewDirections.glsl"
#include "/lib/sampling/BlueNoise.glsl"
#include "/lib/surface/GGX.glsl"
#include "/lib/frame/Projection.glsl"
#include "/lib/surface/GBuffer.glsl"
#include "/lib/surface/LabPBR.glsl"
#include "/lib/surface/SpecularResponse.glsl"
#include "/lib/sampling/SpecularTrace.glsl"
#include "/lib/sampling/SpecularSampling.glsl"
#include "/lib/history/LightLayout.glsl"
#include "/lib/history/ReflectionPose.glsl"
#include "/lib/environment/MirrorSky.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
#include "/lib/sampling/PrimarySampling.glsl"
#include "/lib/trace/TraceOrder.glsl"

layout(rgba16f) uniform writeonly image2D colorimg4;
#ifdef LUM_SHARED_CONNECTION
layout(rgba32f) uniform readonly image2D prevGuideImg;
layout(rgba16f) uniform readonly image2D scratchImg;
#endif
#if (defined(SPECULAR_REFLECTIONS) && SPECULAR_LOBE_MODE != 0) || defined(ENTITY_REFLECTION_HISTORY)
layout(rgba16f) uniform writeonly image2D glossWorkImg;
#endif

vec4 traceSpecularPixel(ivec2 px, ivec2 bnPx, float depth, float roughness, float f0Raw) {
    vec3 geoNormal, shadeNormal;
    readGBufferNormals(px, geoNormal, shadeNormal);

    vec2 uv = (vec2(px) + 0.5) * texelSize();
    // Always unjitter with screenToView() to match depthtex1's TAA-jittered rasterization,
    // and compute viewDir from the actual view-bobbed camera eye (gbufferModelViewInverse[3].xyz),
    // never un-bobbed vec3(0.0), so mirror reflections stay 100% optically stationary while walking!
    vec3 viewPos   = screenToView(vec3(uv, depth));
    vec3 worldPos  = viewToWorld(viewPos);
    vec3 eyeToSurf = mat3(gbufferModelViewInverse) * viewPos;
    float camDist;
    vec3 viewDir = surfaceToEye(eyeToSurf, camDist); // toward actual bobbed camera eye in world space

    // Grazing normal-map horizon fix: prevent steep normal-mapped tile bevels from facing away
    // from a grazing camera viewDir (which would reflect underground into pitch-black tile grooves!).
    shadeNormal = fixGrazingShadeNormal(shadeNormal, geoNormal, viewDir);

    int sampleIndex = frameCounter;
    #ifdef SPECULAR_CHECKERBOARD
        // Rough reflections trace every other frame. Full-rate mirrors use the exact direction.
        sampleIndex >>= 1;
    #endif

    #if SPECULAR_LOBE_MODE == 0
        vec3 H;
        vec3 rayDir = sampleReflectionDirection(viewDir,shadeNormal,roughness,roughness >= 0.16 ? bnPx : px,sampleIndex,H);
    #else
        vec3 rayDir = reflect(-viewDir, shadeNormal);
    #endif
    bool roughReflection = !usesMirrorDirection(roughness);
    #if SPECULAR_LOBE_MODE != 0
    if (roughReflection) {
        vec2 noise = sampleBlueNoiseRG(roughness >= 0.16 ? bnPx : px, sampleIndex);
        rayDir = sampleGlossCore(viewDir, shadeNormal, roughness, noise);
    }
    #endif

    float hitDist;
    uint entityPose;

    // Reuse the primary connection for glossy NEE and reverse MIS when available.
    vec3 lumF0 = evalLabPBRF0(f0Raw, isLabPBRMetal(f0Raw)
        ? srgbToLinear(unpackUnorm4x8(texelFetch(colortex1, px, 0).r).rgb) : vec3(0.0));
    float lumNdotV = max(dot(shadeNormal, viewDir), 1e-4);
    vec3 lumEnv = evalEnvBRDF(lumF0, lumNdotV, roughness);
    float lumAlpha = max(roughness * roughness, 0.004);
    float lumPNee = 0.0;
    vec3 lumGlossyNee = vec3(0.0);
    uint slot = 0u, count = 0u;
    #if SPECULAR_LOBE_MODE == 0
    if (roughReflection) {
        #ifdef LUM_SHARED_CONNECTION
            PrimarySample proposal = unpackPrimarySample(imageLoad(scratchImg, px));
            slot = proposal.slot;
            count = proposal.count;
            PrimaryLight light = unpackPrimaryLight(imageLoad(prevGuideImg, primaryGlossPixel(px, frameCounter)));
            lumGlossyNee = light.radiance;
            lumPNee = light.probability;
        #else
            float irr, sun;
            if (lumLookupCell(worldPos, geoNormal, true, slot, count, irr, sun) && count > 0u) {
                lumPNee = lumPrimaryProbability(worldPos, shadeNormal, viewDir, irr);
                uint rng = lumMixBits(uint(px.x) + uint(px.y) * 65536u) ^ lumMixBits(uint(frameCounter) * 0x9e3779b9u + 29u);
                if (lumRand(rng) < lumPNee) {
                    LumConnection c;
                    if (lumConnectLight(worldPos, geoNormal, slot, count, rng, c))
                        lumGlossyNee = lumGlossyConnection(c, lumPNee, shadeNormal, viewDir, lumF0, lumAlpha, lumEnv);
                }
            }
        #endif
    }
    #endif

    // A rejected continuation has no hit distance, but its independent
    // light connection is still a valid sample of the glossy lobe.
    float NdotL = dot(shadeNormal, rayDir);
    if (NdotL <= 1e-4) {
        #ifdef ENTITY_REFLECTION_HISTORY
            if (!roughReflection) imageStore(glossWorkImg, glossHitPixel(px), vec4(0.0));
        #endif
        return vec4(lumGlossyNee, 0.0);
    }

    // Normal-mapped bevel/bump reflection dipping below the macro plane:
    // lift smoothly onto the grazing macro horizon instead of returning pitch-black 0.0!
    vec3 clampedRayDir = clampReflectionAboveGeo(rayDir, geoNormal, viewDir);
    if (clampedRayDir != rayDir) {
        rayDir = clampedRayDir;
        #if SPECULAR_LOBE_MODE == 0
            H = normalize(viewDir + rayDir);
            NdotL = max(dot(shadeNormal,rayDir),1e-4);
        #endif
    }

    bool lumUseNee = lumPNee > 0.0;
    float lumPdfSpec = 1.0;
    if (roughReflection) {
        #if SPECULAR_LOBE_MODE == 0
        vec3 lumH = H;
        #else
        vec3 lumH = normalize(viewDir + rayDir);
        #endif
        lumPdfSpec = lumPdfBoundedVNDF(lumNdotV, saturate(dot(shadeNormal, lumH)), lumAlpha);
    }
    // Only the primary surface determines the bounded-VNDF weight.
    // Finish this calculation before traversal so H, F0 and the BRDF
    // normalization need not stay live across the full intersection loop.
    #if SPECULAR_LOBE_MODE == 0
        vec3 reflectionWeight = vec3(1.0);
        if (roughReflection) {
            float alpha = max(roughness * roughness,0.002);
            float VdotH = saturate(dot(viewDir,H));
            float g2OverG1 = smithGGX_BoundedWeight(lumNdotV, NdotL, alpha);
            reflectionWeight = clamp(fresnelSchlick(lumF0,VdotH) * g2OverG1 / max(lumEnv, vec3(1e-3)),vec3(0.0),vec3(4.0));
        }
    #endif
    vec3 rayOrig = makeCornerSafeRayOrigin(worldPos, geoNormal, viewDir, camDist);
    vec3 skyThroughput;
    vec3 radiance = traceVoxelReflectionEx(rayOrig, rayDir, roughness, bnPx, hitDist, entityPose, skyThroughput,
        lumRayOrigin(worldPos, geoNormal), slot, count, lumPNee, lumPdfSpec, lumUseNee, vec3(1.0));
    if (maxOf(skyThroughput) > 0.0) {
        // This pass runs before the current frame's sky is available.
        float visibility = reflectionSkyVisibility(readGBuffer(px).skyLight);
        radiance += skyThroughput * sampleReflectionSky(rayDir, !roughReflection, false, visibility);
    }

    #if SPECULAR_LOBE_MODE == 0
        radiance *= reflectionWeight;
        if (lumUseNee) radiance += lumGlossyNee;
    #endif
    #if defined(SPECULAR_REFLECTIONS) && SPECULAR_LOBE_MODE != 0
        vec3 originOffset = rayOrig - worldPos;
        if (roughReflection && hitDist > 0.0 && hitDist < 65504.0) {
            vec3 hitView = viewPos + mat3(gbufferModelView) * (originOffset + rayDir * hitDist);
            imageStore(glossWorkImg,glossHitPixel(px),vec4(hitView,0.0));
        }
    #endif
    #ifdef ENTITY_REFLECTION_HISTORY
        // Two exact half-float integers store the pose in the mirror pixel's unused hit tile.
        if (!roughReflection) imageStore(glossWorkImg, glossHitPixel(px),
            encodeReflectionPose(entityPose));
    #endif
    radiance = max(radiance, vec3(0.0));
    if (any(isnan(radiance)) || any(isinf(radiance))) radiance = vec3(0.0);

    return vec4(radiance, hitDist);
}

// A skipped sample has negative distance. A traced ray below the horizon has zero distance.
vec4 resolveSpecularPixel(ivec2 px, ivec2 noisePixel, bool mirrorOnly) {
    const vec4 skipped = vec4(0.0, 0.0, 0.0, -1.0);
    #ifdef SPECULAR_REFLECTIONS
        float depth = texelFetch(depthtex1, px, 0).r;
        if (depth >= 0.999999) return skipped;
        float roughness, f0;
        bool hand;
        readGBufferSpecMask(px, roughness, f0, hand);
        if (!hasSpecularTrace(roughness, f0, hand)) return skipped;
        if (mirrorOnly && !usesMirrorDirection(roughness)) return skipped;
        return traceSpecularPixel(px, noisePixel, depth, roughness, f0);
    #else
        return skipped;
    #endif
}

void main() {
    ivec2 res = ivec2(screenSize());
    ivec2 noisePixel;
    bool mirrorOnly;
    #ifdef ORDER_SPECULAR_RAYS
        ivec2 tid = orderedTracePixel();
    #else
        ivec2 tid = ivec2(gl_GlobalInvocationID.xy);
    #endif
    ivec2 px = specularPixel(tid, res.y, noisePixel, mirrorOnly);
    if (any(greaterThanEqual(px, res))) return;
    imageStore(colorimg4, px, resolveSpecularPixel(px, noisePixel, mirrorOnly));
}
