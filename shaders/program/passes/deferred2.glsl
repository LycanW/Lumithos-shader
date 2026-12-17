#define LUMI_READONLY_REFLECTION_GEOMETRY
#define LUMI_OPAQUE_TERRAIN_TRACE

// Pass: Specular Reflection (one path sample, configurable bounce limit)
#define VOXEL_TRACE_REGROUP
#include "/lib/SpecularTrace.glsl"
#undef VOXEL_TRACE_REGROUP
#include "/lib/ScreenHistory.glsl"
#include "/lib/SpecularSampling.glsl"
#include "/fx/lib/MirrorSky.glsl"

layout(local_size_x = 8, local_size_y = 8) in;

layout(rgba16f) uniform writeonly image2D colorimg4;
#if (defined(SPECULAR_REFLECTIONS) && SPECULAR_LOBE_MODE != 0) || defined(ENTITY_REFLECTION_HISTORY)
layout(rgba16f) uniform writeonly image2D glossWorkImg;
#endif

#ifdef SPECULAR_SSR
bool trySpecularHistory(vec3 viewPos, vec3 geoNormal, vec3 rayDir, ivec2 bnPx,
                        out vec3 radiance, out float hitDist) {
    ScreenReflectionHit hit;
    vec4 lighting;
    float dither = stbn2D(bnPx, frameCounter, 10u).x;
    if (!traceScreenHistory(viewPos, geoNormal, rayDir, 24, dither, hit, lighting)) return false;

    float roughness, f0;
    unpackGBufferSpec(hit.materialWord, roughness, f0);
    #if SPECULAR_BOUNCES > 1
        bool directional = specularBounceShare(roughness, f0) > 0.0;
    #else
        bool directional = isLabPBRMetal(f0) && usesMirrorDirection(roughness);
    #endif
    if (directional && hasReflectionVoxel(hit.voxel)) return false;
    radiance = min(max(lighting.rgb, vec3(0.0)), vec3(12.0));
    hitDist = hit.distance;
    return true;
}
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
    float camDist  = length(eyeToSurf);
    vec3 viewDir   = -eyeToSurf / max(camDist, 1e-4); // toward actual bobbed camera eye in world space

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

    float NdotL = dot(shadeNormal, rayDir);
    if (NdotL <= 1e-4) {
        #ifdef ENTITY_REFLECTION_HISTORY
            if (!roughReflection) imageStore(glossWorkImg, glossHitPixel(px), vec4(0.0));
        #endif
        return vec4(0.0, 0.0, 0.0, 0.0);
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

    vec3 radiance = vec3(0.0);
    float hitDist;
    uint entityPose = 0u;
    bool ssrHit = false;
    #if defined(SPECULAR_REFLECTIONS) && SPECULAR_LOBE_MODE != 0
        vec3 originOffset = geoNormal * 0.04;
    #endif

    #ifdef SPECULAR_SSR
        // Keep smooth surfaces on the geometry path, including off-screen mirrors.
        if (frameCounter > 1 && roughness >= 0.25) {
            ssrHit = trySpecularHistory(viewPos, geoNormal, rayDir, bnPx, radiance, hitDist);
        }
    #endif

    if (!ssrHit) {
        vec3 rayOrig = makeCornerSafeRayOrigin(worldPos, geoNormal, viewDir, camDist);
        vec3 skyThroughput;
        radiance = traceVoxelReflection(rayOrig, rayDir, roughness, bnPx, SPECULAR_MAX_STEPS, hitDist, entityPose, skyThroughput);
        if (maxOf(skyThroughput) > 0.0) {
            // This pass runs before the current frame's sky is available.
            float visibility = reflectionSkyVisibility(readGBuffer(px).skyLight);
            radiance += skyThroughput * sampleReflectionSky(rayDir, !roughReflection, false, visibility);
        }
        #if defined(SPECULAR_REFLECTIONS) && SPECULAR_LOBE_MODE != 0
            originOffset = rayOrig - worldPos;
        #endif
    }

    #if SPECULAR_LOBE_MODE == 0
        if (roughReflection) {
            float NdotV = max(dot(shadeNormal,viewDir),1e-4);
            float alpha = max(roughness * roughness,0.002);
            float VdotH = saturate(dot(viewDir,H));
            float g2OverG1 = smithGGX_BoundedWeight(NdotV,NdotL,alpha);
            vec3 albedoLin = isLabPBRMetal(f0Raw) ? srgbToLinear(unpackUnorm4x8(texelFetch(colortex1,px,0).r).rgb) : vec3(0.0);
            vec3 F0 = evalLabPBRF0(f0Raw,albedoLin);
            vec3 envBRDF = evalEnvBRDF(F0,NdotV,roughness);
            radiance *= clamp(fresnelSchlick(F0,VdotH) * g2OverG1 / max(envBRDF,vec3(1e-3)),vec3(0.0),vec3(4.0));
        }
    #endif
    #if defined(SPECULAR_REFLECTIONS) && SPECULAR_LOBE_MODE != 0
        if (roughReflection && hitDist > 0.0 && hitDist < 65504.0) {
            vec3 hitView = viewPos + mat3(gbufferModelView) * (originOffset + rayDir * hitDist);
            imageStore(glossWorkImg,glossHitPixel(px),vec4(hitView,0.0));
        }
    #endif
    #ifdef ENTITY_REFLECTION_HISTORY
        // Two exact half-float integers store the pose in the mirror pixel's unused hit tile.
        if (!roughReflection) imageStore(glossWorkImg, glossHitPixel(px),
            vec4(vec2(uvec2(entityPose & 2047u, entityPose >> 11u)), 0.0, 0.0));
    #endif
    float specClamp = (roughness < 0.12) ? 32.0 : 12.0;
    radiance = min(max(radiance, vec3(0.0)), vec3(specClamp));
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
    ivec2 px = specularPixel(ivec2(gl_GlobalInvocationID.xy), res.y, noisePixel, mirrorOnly);
    if (any(greaterThanEqual(px, res))) return;
    imageStore(colorimg4, px, resolveSpecularPixel(px, noisePixel, mirrorOnly));
}
