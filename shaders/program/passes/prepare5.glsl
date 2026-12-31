#define LUMI_READONLY_REFLECTION_GEOMETRY
#define LUMI_OPAQUE_TERRAIN_TRACE
#define LUMI_TRACE_VISIBILITY
#include "/program/IrisBindings.glsl"
#include "/lib/core/Color.glsl"
#include "/lib/environment/Atmosphere.glsl"
#include "/lib/sampling/EmitterSampling.glsl"
#include "/lib/lighting/HitLighting.glsl"
#include "/lib/cache/RadianceCache.glsl"
#include "/lib/sampling/SamplingStorage.glsl"
#include "/lib/sampling/LightSampling.glsl"

layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(1, 1, 1);

uniform ivec2 eyeBrightness;
#define RESOLVE_CAMERA_LIGHT
#include "/lib/frame/FrameAtlas.glsl"

shared vec3 skyDirections[64];
shared vec3 openSky[64];
shared vec4 skyRadiance[64];  // rgb: camera-visible sky, a: transmitted sky visibility [0..1]
shared vec3 handRadiance[64]; // full-sphere indirect GI (sky + bounce + residual emission)

void main() {
    uint index = gl_LocalInvocationIndex;

    // 64 equal-area full-sphere Fibonacci directions around the camera.
    // All hand pixels share this deterministic, noise-free local lighting probe.
    float y = ((float(index) + 0.5) / float(gl_WorkGroupSize.x)) * 2.0 - 1.0;
    float azimuth = float(index) * 2.39996323;
    float radius = sqrt(max(1.0 - y * y, 0.0));
    vec3 direction = vec3(radius * cos(azimuth), y, radius * sin(azimuth));
    skyDirections[index] = direction;
    openSky[index] = diffuseSky(direction);
    skyRadiance[index] = vec4(0.0);
    handRadiance[index] = vec3(0.0);

    #ifdef DIFFUSE_PATH_TRACING
        TraceHit hit = traceScene(vec3(0.0), direction, CAMERA_PROBE_LOD, true);
        vec3 gi = vec3(0.0);
        vec3 bounce = vec3(0.0);
        if (hit.hit ? hit.dist > 0.0 : !hit.exitedGrid) {
            bounce = sampleSurfaceCache(hit.worldPos, hit.hit ? hit.normal : -direction,
                                        sharcPositionSeed(hit.worldPos), false, hit.hit);
        }
        if (hit.hit) {
            vec3 emitted = lumHitEmission(hit);
            // Local camera lighting already integrates this share. A hit on an
            // unlisted face (even in a listed cell) still carries full emission.
            uint raw = EMITTER_INVALID_INDEX;
            if (maxOf(emitted) > 0.0 && lumEmitterOfHit(hit, raw)
                    && emitterHitMass(lightList.shapes[raw], hit) > 0.0) {
                emitted *= 1.0 - cameraLightShare(lightList.lights[raw], worldToVoxelPos(vec3(0.0)));
            }
            vec3 lightDir = getShadowLightDir();
            vec3 direct = evaluateHitDirect(hit, direction, lightDir);
            gi = evaluateDiffuseHit(hit, direction, emitted, lightDir, direct, bounce);
            gi *= hit.throughput;
        } else if (hit.exitedGrid) {
            #ifdef LUMITHOS_OVERWORLD
                if (eyeBrightness.y > 0)
            #endif
                {
                    gi = openSky[index] * hit.throughput;
                    float vis = saturate(luma(hit.throughput));
                    #ifdef LUMITHOS_OVERWORLD
                        if (direction.y >= 0.0) skyRadiance[index] = vec4(gi, vis);
                    #else
                        skyRadiance[index] = vec4(gi, vis);
                    #endif
                }
        } else {
            gi = bounce * hit.throughput;
        }
        if (any(isnan(gi)) || any(isinf(gi))) gi = vec3(0.0);
        handRadiance[index] = clamp(gi, vec3(0.0), vec3(16.0));
    #endif
    barrier();

    // Full-sphere solid angle is 4*pi; Lambertian normalization divides by pi -> 4 / N.
    float scale = 4.0 / float(gl_WorkGroupSize.x);
    vec3 skyIrr = vec3(0.0);
    float skyVis = 0.0;
    vec3 openIrr = vec3(0.0);
    vec3 handIrr = vec3(0.0);
    if (index < 6u) {
        vec3 axis = vec3(0.0);
        axis[index / 2u] = (index & 1u) == 0u ? 1.0 : -1.0;
        for (uint ray = 0u; ray < gl_WorkGroupSize.x; ++ray) {
            float cosine = max(dot(axis, skyDirections[ray]), 0.0);
            if (cosine <= 0.0) continue;
            #ifdef LUMITHOS_OVERWORLD
                if (skyDirections[ray].y >= 0.0) {
                    skyIrr += skyRadiance[ray].rgb * cosine;
                    skyVis += skyRadiance[ray].a * cosine;
                    openIrr += openSky[ray] * cosine;
                }
            #else
                skyIrr += skyRadiance[ray].rgb * cosine;
                skyVis += skyRadiance[ray].a * cosine;
                openIrr += openSky[ray] * cosine;
            #endif
            handIrr += handRadiance[ray] * cosine;
        }
        skyIrr *= scale;
        skyVis = saturate(skyVis * scale);
        openIrr *= scale;
        handIrr *= scale;

        #ifdef DIFFUSE_PATH_TRACING
            vec3 directSum = vec3(0.0);
            uint groups = (EMITTER_SET_SIZE + CAMERA_BATCH - 1u) / CAMERA_BATCH;
            for (uint g = 0u; g < groups; ++g) {
                directSum += imageLoad(exposureImg, cameraPartialCoord(g, index)).rgb;
            }
            if (!any(isnan(directSum)) && !any(isinf(directSum))) {
                handIrr += min(max(directSum, vec3(0.0)), vec3(16.0));
            }
        #endif
        imageStore(exposureImg, irradianceCoord(int(index), IRRADIANCE_CAMERA), vec4(skyIrr, skyVis));
        imageStore(exposureImg, irradianceCoord(int(index), IRRADIANCE_OPEN), vec4(openIrr, 1.0));
        imageStore(exposureImg, irradianceCoord(int(index), IRRADIANCE_HAND), vec4(handIrr, 1.0));
    }

    // Clear per-frame sampling queues after prepare4 consumed them and before
    // this frame's deferred passes enqueue the next batch.
    barrier();
    lumResetSamplingQueuesAt(index, gl_WorkGroupSize.x);
}
