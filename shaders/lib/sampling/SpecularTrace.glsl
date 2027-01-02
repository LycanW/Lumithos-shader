#ifndef LIB_SPECULAR_TRACE_GLSL
#define LIB_SPECULAR_TRACE_GLSL

#include "/lib/sampling/BlueNoise.glsl"
#include "/lib/surface/GGX.glsl"
#include "/lib/surface/LabPBR.glsl"
#include "/lib/surface/SpecularResponse.glsl"

#ifndef LUMI_TRACE_ENTITIES
#error Reflection passes must request entity hits before including trace modules
#endif
#include "/lib/trace/Raytrace.glsl"
#include "/lib/sampling/ReflectionExit.glsl"
#include "/lib/lighting/HitLighting.glsl"
#include "/lib/cache/RadianceCache.glsl"
#include "/lib/sampling/SamplingMath.glsl"
#if defined(LUMI_SPECULAR_NEE)
#include "/lib/sampling/LightSampling.glsl"
#endif
#include "/lib/sampling/GlossLobe.glsl"

vec3 sampleReflectionDirection(vec3 viewDir, vec3 shadeNormal, float roughness, ivec2 samplePx, int sampleIndex, out vec3 H) {
    H = shadeNormal;
    if (usesMirrorDirection(roughness)) return reflect(-viewDir, shadeNormal);
    float alpha = max(roughness * roughness, 0.004);
    vec3 dir = lumSampleUnbiasedBoundedVNDF(viewDir, shadeNormal, alpha,
                                            sampleBlueNoiseRG(samplePx, sampleIndex));
    H = normalize(viewDir + dir);
    return dir;
}

bool hasReflectionVoxel(ivec3 voxel) {
    return inVoxelBounds(voxel) && cellHasTerrain(texelFetch(voxelGridTex, voxel, 0).r);
}

#if SPECULAR_BOUNCES > 1 && !defined(STAGE_OPAQUE_SPECULAR)
// The GGX peak at normal incidence relative to a unit Lambertian BRDF is
// F / (4 * alpha^2). Use the path-weighted peak as a directionality proxy.
// Only a broad, weak lobe can be closed with cached irradiance. The first
// hit, its emission, sharp chains and underwater rays keep their full weight.
float cachedLayerShare(TraceHit hit, float noV, float share, vec3 throughput, vec3 interfaceResponse) {
    if (share <= 0.0 || usesMirrorDirection(hit.roughness) || maxOf(interfaceResponse) >= 1.0) return 0.0;
    float alpha = max(hit.roughness * hit.roughness, 0.002);
    vec3 f = fresnelSchlick(evalLabPBRF0(hit.f0, hit.albedo), saturate(noV));
    float peak = maxOf(interfaceResponse * throughput * f) / (4.0 * alpha * alpha);
    return share * (1.0 - smoothstep(0.25, 1.0, peak));
}
#endif

vec3 traceVoxelReflectionEx(vec3 rayOrig, vec3 rayDir, float roughness, ivec2 bnPx,
                            float skyLight, bool airPath, out float hitDist, out uint entityPose, out ReflectionExit sky,
                            vec3 lightOrigin, uint lumSlot, uint lumCount, float lumPNee,
                            float lumPdfSpec, bool useLumNee, vec3 interfaceResponse) {
    vec3 radiance = vec3(0.0);
    vec3 throughput = vec3(1.0);
    hitDist = 0.0; // No measured geometry distance for a cache fallback.
    entityPose = 0u;
    sky = ReflectionExit(vec3(0.0), 0.0);
    vec3 lightDir = getShadowLightDir();
    // A path leaves the volume at most once. Separate terminal sky work
    // from the material loop; zero distance still permits the local prior.
    float exitDistance = -1.0;
    int bounce = 0;
    for (; bounce < SPECULAR_BOUNCES; ++bounce) {
        float specLod = roughness < 0.25 ? 0.0 : 1.0;
        #if defined(LUMI_SPECULAR_NEE) && SPECULAR_LOBE_MODE == 0
            if (bounce == 0) specLod = LUM_CONNECTION_LOD;
        #endif
        TraceHit hit = traceScene(rayOrig, rayDir, specLod, true, true);
        #ifdef ENTITY_REFLECTION_HISTORY
            if (hit.entityPose != 0u) entityPose = hit.entityPose;
        #endif
        throughput *= hit.throughput;
        // The spatial filter reconstructs the first hit position along the original ray.
        if (bounce == 0) hitDist = hit.hit ? hit.dist : (hit.exitedGrid ? 65504.0 : 0.0);
        if (hit.exitedGrid && !hit.hit) {
            exitDistance = hit.exitDistance;
            break;
        }
        if (hit.hit && hit.dist <= 0.0) break;

        bool metal = hit.hit && isLabPBRMetal(hit.f0);
        #if SPECULAR_BOUNCES > 1
            vec3 view = -rayDir;
            float noV = dot(hit.normal, view);
            float share = hit.hit && bounce + 1 < SPECULAR_BOUNCES && noV > 1e-4
                ? specularTraceWeight(hit.roughness, metal) : 0.0;
        #else
            const float share = 0.0;
        #endif
        #if SPECULAR_BOUNCES > 1 && !defined(STAGE_OPAQUE_SPECULAR)
            float cachedShare = cachedLayerShare(hit, noV, share, throughput, interfaceResponse);
        #else
            const float cachedShare = 0.0;
        #endif
        vec3 cached = vec3(0.0);
        // Interior misses read full irradiance. Only a surface hit queues
        // a seed and excludes direct sunlight, evaluated separately below.
        if (!metal || cachedShare > 0.0 || (share <= 0.0 && !usesMirrorDirection(hit.roughness))) {
            uint seed = !hit.hit || roughness < 0.25
                ? sharcPositionSeed(hit.worldPos)
                : sharcNoiseSeed(stbn2D(bnPx, frameCounter, 6u));
            cached = sampleSurfaceCache(hit.worldPos, hit.hit ? hit.normal : -rayDir, seed, hit.hit, hit.hit);
        }
        if (!hit.hit) {
            radiance += throughput * cached;
            break;
        }

        float emission = specularHitEmission(hit, rayOrig, roughness);
        #if defined(LUMI_SPECULAR_NEE)
        if (useLumNee && bounce == 0 && emission > 0.0) {
            float cosY = dot(hit.normal, -rayDir);
            if (cosY > 0.0) {
                float misW = lumReverseMisWeight(lightOrigin, hit, cosY, lumPdfSpec, false,
                                                 lumSlot, lumCount, lumPNee);
                radiance += throughput * hit.albedo * (emission * EMISSIVE_SCALE) * misW;
            }
        } else
        #endif
        {
            radiance += throughput * hit.albedo * (emission * EMISSIVE_SCALE);
        }

        vec3 direct = evaluateHitDirect(hit, rayDir, lightDir);

        // Terminal conductors use the local environment. A continuing
        // conductor receives its environment only through the split below.
        vec3 localCache = metal && share > 0.0 ? vec3(0.0) : cached;
        vec3 local = secondaryHitLighting(hit, rayDir, lightDir, direct, localCache, usesMirrorDirection(roughness));
        if (share <= 0.0) {
            radiance += throughput * local;
            break;
        }

        #if SPECULAR_BOUNCES > 1
            vec3 f0 = evalLabPBRF0(hit.f0, hit.albedo);
            vec3 envWeight = evalEnvBRDF(f0, noV, hit.roughness);
            radiance += throughput * local * (metal ? vec3(1.0) : vec3(1.0) - share * envWeight);

            #if !defined(STAGE_OPAQUE_SPECULAR)
                // Reserve the full lobe once. Only the traced remainder
                // goes through the directional estimator and roulette.
                radiance += throughput * (cachedShare * envWeight) * cached;
                share -= cachedShare;
                if (share <= 0.0) break;
            #endif
            vec3 nextDir = reflect(rayDir, hit.normal);
            vec3 nextWeight = fresnelSchlick(f0, noV);
            if (!usesMirrorDirection(hit.roughness)) {
                vec2 sampleUV = stbn2D(bnPx, frameCounter, 19u + uint(bounce));
                #if SPECULAR_LOBE_MODE == 0
                    vec3 h;
                    nextDir = sampleGGXVNDF(view, hit.normal, hit.roughness, sampleUV, h);
                    float noL = dot(hit.normal, nextDir);
                    if (noL <= 1e-4) break;
                    nextWeight = fresnelSchlick(f0, saturate(dot(view, h))) *
                        smithGGX_BoundedWeight(noV, noL, max(hit.roughness * hit.roughness, 0.002));
                #else
                    nextDir = sampleGlossCore(view, hit.normal, hit.roughness, sampleUV);
                    if (dot(hit.normal, nextDir) <= 1e-4) break;
                    nextWeight = envWeight;
                #endif
            }
            throughput *= share * nextWeight;
            // Roulette only changes the suffix. Keep a sharp chain deterministic.
            if (!usesMirrorDirection(max(roughness, hit.roughness))) {
                float keep = clamp(sqrt(maxOf(throughput)), 0.125, 1.0);
                uint draw = lumMixBits(uint(bnPx.x) + (uint(bnPx.y) << 16u))
                          ^ lumMixBits(uint(frameCounter) * LUM_RNG_STEP + 0x610c4c3du + uint(bounce));
                float u = lumRand(draw);
                #if defined(TRACK2_RAY_ORDER) && !defined(SPECULAR_CHECKERBOARD) && defined(STAGE_OPAQUE_SPECULAR)
                    // Only the reordered opaque queue has a spatial reconstruction pass.
                    // Raster neighbors on water need independent suffix decisions.
                    uvec2 tile = gl_WorkGroupID.xy;
                    uint stripe = (gl_LocalInvocationIndex & 32u) >> 3u;
                    uint phase = lumMixBits(uint(frameCounter) * LUM_RNG_STEP + 0x3ba92a17u + uint(bounce));
                    uint band = lumMixBits(phase ^ (tile.x | (tile.y << 16u))) >> 29u;
                    u = float(((band ^ stripe) << 21u) | uint(u * 2097152.0)) * (1.0 / 16777216.0);
                #endif
                if (u >= keep) break;
                throughput /= keep;
            }
            rayOrig = makeCornerSafeRayOrigin(hit.worldPos, hit.normal, view, hit.dist);
            rayDir = nextDir;
            skyLight = hit.skyLight;
            roughness = max(roughness, hit.roughness);
        #endif
    }
    if (exitDistance >= 0.0) {
        float visibility = reflectionExitVisibility(skyLight, rayOrig, rayDir, exitDistance, airPath);
        if (bounce == 0) sky = ReflectionExit(throughput, visibility);
        #if SPECULAR_BOUNCES > 1
        else if (visibility > 0.0) radiance += throughput * visibility * diffuseSky(rayDir);
        #endif
    }
    return radiance;
}

vec3 traceLayerReflection(vec3 rayOrig, vec3 rayDir, float roughness, ivec2 bnPx,
                          vec3 interfaceResponse, float skyLight, bool airPath,
                          out float hitDist, out uint entityPose, out ReflectionExit sky) {
    return traceVoxelReflectionEx(rayOrig, rayDir, roughness, bnPx, skyLight, airPath, hitDist, entityPose, sky,
                                  vec3(0.0), 0u, 0u, 0.0, 1.0, false, interfaceResponse);
}

#endif
