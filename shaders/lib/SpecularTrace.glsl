#ifndef LIB_SPECULAR_TRACE_GLSL
#define LIB_SPECULAR_TRACE_GLSL

#define VOXEL_TRACE_ALLOW_ENTITIES
#define TRACE_LOCAL_LIGHTS
#include "/lib/Raytrace.glsl"
#undef TRACE_LOCAL_LIGHTS
#undef VOXEL_TRACE_ALLOW_ENTITIES
#include "/lib/HitLighting.glsl"
#include "/lib/RadianceCache.glsl"
#include "/lib/LumistralSampling.glsl"
#include "/lib/GlossLobe.glsl"

vec3 sampleReflectionDirection(vec3 viewDir, vec3 shadeNormal, float roughness, ivec2 samplePx, int sampleIndex, out vec3 H) {
    H = shadeNormal;
    if (usesMirrorDirection(roughness)) return reflect(-viewDir, shadeNormal);
    float alpha = max(roughness * roughness, 0.004);
    vec3 dir = lumSampleUnbiasedBoundedVNDF(viewDir, shadeNormal, alpha,
                                            sampleBlueNoiseRG(samplePx, sampleIndex));
    H = normalize(viewDir + dir);
    return dir;
}

float specularBounceShare(float roughness, float f0) {
    return isLabPBRMetal(f0) ? 1.0 : 1.0 - smoothstep(0.50, SPECULAR_ROUGH_CUTOFF, roughness);
}

bool hasReflectionVoxel(ivec3 voxel) {
    return inVoxelBounds(voxel) && cellHasTerrain(texelFetch(voxelGridTex, voxel, 0).r);
}

vec3 traceVoxelReflectionEx(vec3 rayOrig, vec3 rayDir, float roughness, ivec2 bnPx,
                            out float hitDist, out uint entityPose, out vec3 skyThroughput,
                            vec3 primaryX, uint lumSlot, uint lumCount, float lumPNee,
                            float lumPdfSpec, bool useLumNee) {
    vec3 radiance = vec3(0.0);
    vec3 throughput = vec3(1.0);
    float bounceSkyLight = 0.0;
    hitDist = 0.0; // No measured geometry distance for a cache fallback.
    entityPose = 0u;
    skyThroughput = vec3(0.0);
    vec3 lightDir = getShadowLightDir();
    for (int bounce = 0; bounce < SPECULAR_BOUNCES; ++bounce) {
        float specLod = roughness < 0.25 ? 0.0 : 1.0;
        TraceHit hit = traceScene(rayOrig, rayDir, specLod, true, true);
        #ifdef ENTITY_REFLECTION_HISTORY
            if (hit.entityPose != 0u) entityPose = hit.entityPose;
        #endif
        throughput *= hit.throughput;
        // The spatial filter reconstructs the first hit position along the original ray.
        if (bounce == 0) hitDist = hit.hit ? hit.dist : (hit.exitedGrid ? 65504.0 : 0.0);
        if (!hit.hit) {
            // Only an unobstructed first ray can reuse the visible sky. Keep
            // any glass/water transmission it accumulated on the way out.
            if (!hit.exitedGrid)
                radiance += throughput * readRadianceCache(hit.worldPos, -rayDir);
            else if (bounce == 0)
                skyThroughput = throughput;
            else {
                float visibility = reflectionSkyVisibility(bounceSkyLight);
                if (visibility > 0.0) radiance += throughput * visibility * evalSky(rayDir, false);
            }
            break;
        }
        if (hit.dist <= 0.0) break;

        float emission = specularHitEmission(hit, rayOrig, roughness);
        if (useLumNee && bounce == 0 && emission > 0.0) {
            float cosY = dot(hit.normal, -rayDir);
            if (cosY > 0.0) {
                float misW = lumReverseMisWeight(primaryX, hit, cosY, lumPdfSpec,
                                                 lumSlot, lumCount, lumPNee);
                radiance += throughput * hit.albedo * (emission * EMISSIVE_SCALE) * misW;
            }
        } else {
            radiance += throughput * hit.albedo * (emission * EMISSIVE_SCALE);
        }

        vec3 direct = evaluateHitDirect(hit, rayDir, lightDir);

        #if SPECULAR_BOUNCES > 1
            vec3 view = -rayDir;
            float noV = dot(hit.normal, view);
            float share = bounce + 1 < SPECULAR_BOUNCES && noV > 1e-4
                ? specularBounceShare(hit.roughness, hit.f0) : 0.0;
        #else
            const float share = 0.0;
        #endif
        bool metal = isLabPBRMetal(hit.f0);
        vec3 cached = vec3(0.0);
        // The diffuse cache can close a broad lobe. A mirror needs directional incident radiance.
        if (!metal || (share <= 0.0 && !usesMirrorDirection(hit.roughness))) {
            if (roughness < 0.25) {
                cached = sampleRadianceCacheSmooth(hit.worldPos, hit.normal);
            } else {
                vec2 noise = stbn2D(bnPx, frameCounter, 6u);
                cached = sampleRadianceCacheStochastic(hit.worldPos, hit.normal, noise);
            }
        }
        vec3 local = secondaryHitLighting(hit, rayDir, lightDir, direct, cached, usesMirrorDirection(roughness));
        if (share <= 0.0) {
            radiance += throughput * local;
            break;
        }

        #if SPECULAR_BOUNCES > 1
            vec3 f0 = evalLabPBRF0(hit.f0, hit.albedo);
            vec3 envWeight = evalEnvBRDF(f0, noV, hit.roughness);
            radiance += throughput * local * (metal ? vec3(1.0) : vec3(1.0) - share * envWeight);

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
            rayOrig = makeCornerSafeRayOrigin(hit.worldPos, hit.normal, view, hit.dist);
            rayDir = nextDir;
            bounceSkyLight = hit.skyLight;
            roughness = max(roughness, hit.roughness);
        #endif
    }
    return radiance;
}

vec3 traceVoxelReflection(vec3 rayOrig, vec3 rayDir, float roughness, ivec2 bnPx,
                          out float hitDist, out uint entityPose, out vec3 skyThroughput) {
    return traceVoxelReflectionEx(rayOrig, rayDir, roughness, bnPx, hitDist, entityPose, skyThroughput,
                                  vec3(0.0), 0u, 0u, 0.0, 1.0, false);
}

#endif
