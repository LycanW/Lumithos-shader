
// Pass: Pure Indirect Diffuse GI (1 SPP + L1 SH vMF Path Guiding + Hybrid 64-Way Trace)
// Direct block-light NEE runs in dedicated lightweight deferred1.csh to eliminate GRF register spilling!
#define VOXEL_TRACE_REGROUP
#include "/lib/Raytrace.glsl"
#undef VOXEL_TRACE_REGROUP
#include "/lib/EmitterContribution.glsl"
#include "/fx/lib/SkyShadow.glsl"
#include "/fx/lib/SurfaceLighting.glsl"
#ifdef DIFFUSE_SSRT
    #define LUMI_SSR_SAMPLE_DEPTH
    #include "/fx/lib/ScreenReflectionTrace.glsl"
    #undef LUMI_SSR_SAMPLE_DEPTH
#endif
#include "/lib/RadianceCache.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
#include "/lib/DiffuseReceiver.glsl"

layout(rgba16f) uniform writeonly image2D colorimg3;

void main() {
    ivec2 bnPx = ivec2(gl_GlobalInvocationID.xy);
    ivec2 px = diffusePixel(bnPx);
    ivec2 res = ivec2(screenSize());
    if (any(greaterThanEqual(px, res))) return;
    int bnSeq = diffuseNoiseIndex();
    vec3 viewPos, worldPos, geoNormal, shadeNormal;
    if (!loadDiffuseReceiver(px, viewPos, worldPos, geoNormal, shadeNormal)) {
        imageStore(colorimg3, px, vec4(0.0));
        return;
    }
    vec2 traceWeights = 1.0 - rasterDiffuseWeights(worldPos);
    if (traceWeights.x <= 0.0) {
        imageStore(colorimg3, px, vec4(0.0, 0.0, 0.0, 64.0));
        return;
    }

    // Register each visible pixel's exact cache cell once per 16 frames.
    // Lower frame bits have already selected the traced pixel in each tile.
    #if DIFFUSE_MODE == 0
        bool registerSurface = ((bnPx.x ^ (frameCounter >> 2)) & 1) == 0 && ((bnPx.y ^ (frameCounter >> 3)) & 1) == 0;
    #elif DIFFUSE_MODE == 1
        bool registerSurface = ((bnPx.x ^ (frameCounter >> 1)) & 3) == 0 && ((bnPx.y ^ (frameCounter >> 3)) & 1) == 0;
    #else
        bool registerSurface = ((px.x ^ frameCounter) & 3) == 0 && ((px.y ^ (frameCounter >> 2)) & 3) == 0;
    #endif

    vec3 guideDir = shadeNormal;
    float guideKappa = 0.0;
    float guideProb = 0.0;
    bool useGuide = queryRCPathGuide(worldPos, geoNormal, registerSurface, stbn2D(bnPx, bnSeq, 3u), guideDir, guideKappa, guideProb);

    vec2 uDir = sampleBlueNoiseRG(bnPx + ivec2(64, 0), bnSeq);
    vec3 rayDir;
    if (useGuide && stbn2D(bnPx, bnSeq, 4u).x < guideProb) {
        rayDir = sampleVMF(guideDir, guideKappa, uDir);
    } else {
        rayDir = sampleCosineHemisphere(shadeNormal, uDir);
    }

    float cosN = dot(rayDir, shadeNormal);
    if (dot(rayDir, geoNormal) <= 1e-4 || cosN <= 1e-4) {
        imageStore(colorimg3, px, vec4(0.0, 0.0, 0.0, 64.0));
        return;
    }

    float pdfCos = cosN * INV_PI;
    float pdfMix = useGuide ? mix(pdfCos, pdfVMF(rayDir, guideDir, guideKappa), guideProb) : pdfCos;
    float weight = pdfCos / max(pdfMix, 1e-5);

    vec3 radiance = vec3(0.0);
    float hitDist = 64.0;
    bool ssrtHit = false;

    #ifdef DIFFUSE_SSRT
        if (frameCounter > 1) {
            vec2 prevHitUV;
            float ssDist;
            ivec3 hitVoxel;
            if (screenSpaceTrace(viewPos + (mat3(gbufferModelView) * geoNormal) * 0.04, rayDir, 8, stbn2D(bnPx, bnSeq, 9u).x, 0.25, prevHitUV, ssDist, hitVoxel)) {
                ivec2 hpx = clamp(ivec2(prevHitUV * screenSize()), ivec2(0), res - 1);
                vec4 prevTap = texelFetch(colortex5, hpx, 0);
                // The screen history bundles emission with reflected light. Use the voxel hit
                // beyond the source range so its emission can be evaluated independently.
                bool canReuseEmitter = !beyondEmitterRange(ssDist);
                if ((prevTap.a <= 0.0 || (canReuseEmitter && !directLightCovers(hitVoxel, worldPos, shadeNormal)))
                    && !any(isnan(prevTap.rgb)) && !any(isinf(prevTap.rgb))) {
                    radiance = min(max(prevTap.rgb, vec3(0.0)), vec3(16.0));
                    hitDist = ssDist;
                    ssrtHit = true;
                }
            }
        }
    #endif

    if (!ssrtHit) {
        vec3 rayOrig = diffuseRayOrigin(viewPos, worldPos, geoNormal);
        TraceHit hit = traceScene(rayOrig, rayDir, DIFFUSE_MAX_STEPS, 1.0, true);
        if (hit.hit) {
            hitDist = hit.dist;
            radiance += indirectHitEmission(hit, rayOrig, shadeNormal);

            vec3 lightDir = getShadowLightDir();
            float NdotL = max(dot(hit.normal, lightDir), 0.0);
            vec3 direct = vec3(0.0);
            if (NdotL > 0.0) {
                vec3 vis = sampleShadowFastRay(hit.worldPos, hit.normal, rayDir);
                direct = getDirectLightColor() * (NdotL * vis);
            }

            // A zero-distance solid-start guard carries no measured surface.
            vec3 bounce = vec3(0.0);
            if (hit.dist > 0.0) bounce = queryRadianceCacheStochastic(hit.worldPos, hit.normal, 0u, stbn2D(bnPx, bnSeq, 5u));
            radiance += secondaryHitLighting(hit, rayDir, lightDir, direct, bounce, false);
            radiance *= hit.throughput;
        } else if (hit.exitedGrid) {
            radiance = evalSky(rayDir, false) * hit.throughput;
        } else {
            radiance = queryRadianceCache(hit.worldPos, -rayDir, 0u, false) * hit.throughput;
        }
    }

    radiance = min(max(radiance * min(weight, 2.0), vec3(0.0)), vec3(16.0));
    if (any(isnan(radiance)) || any(isinf(radiance))) radiance = vec3(0.0);

    // The narrower emitter transition means y >= x. Leave the common weight
    // y for composition so it applies to reprojected filter history as well.
    imageStore(colorimg3, px, vec4(radiance * (traceWeights.x / traceWeights.y), hitDist));
}
