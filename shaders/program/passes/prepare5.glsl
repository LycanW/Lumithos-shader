
#define LUMI_READONLY_REFLECTION_GEOMETRY
#include "/fx/lib/Atmosphere.glsl"
#include "/lib/EmitterSampling.glsl"
#include "/lib/HitLighting.glsl"
#include "/lib/RadianceCache.glsl"
#include "/lib/LumistralSamplingStorage.glsl"
#include "/lib/LumistralSampling.glsl"

layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(1, 1, 1);

uniform ivec2 eyeBrightness;
#define WRITE_FRAME_ATLAS
#include "/fx/lib/FrameAtlas.glsl"

shared vec3 skyDirections[64];
shared vec3 openSky[64];
shared vec4 skyRadiance[64];  // rgb: camera-visible sky, a: transmitted sky visibility [0..1]
shared vec3 handRadiance[64]; // full-sphere indirect GI (sky + bounce + residual emission)
shared vec3 reduceBuf[64];

void accumulateAxes(vec3 dir, vec3 flux, inout vec3 axes[6]) {
    if (dir.x > 0.0) axes[0] += flux * dir.x; else axes[1] += flux * (-dir.x);
    if (dir.y > 0.0) axes[2] += flux * dir.y; else axes[3] += flux * (-dir.y);
    if (dir.z > 0.0) axes[4] += flux * dir.z; else axes[5] += flux * (-dir.z);
}

#ifdef DIFFUSE_PATH_TRACING
// All lanes sample from the same camera point. Build its rank intervals
// once, in the original Z/Y/X order. A point query spans at most
// ceil(2 * reach / cellSize) + 1 cells on each axis, including both ends.
const int cameraSpan = 1 + int(ceil(2.0 * LOCAL_LIGHT_MAX_REACH / float(LIGHT_CELL_SIZE)));
shared uvec2 cameraRanges[cameraSpan * cameraSpan * cameraSpan]; // exclusive rank / compact ends
shared uint cameraRangeCount;
shared uint cameraLightCount;

void gatherCameraEmitters(vec3 vPos) {
    uint count = 0u;
    uint total = 0u;
    if (hasActiveEmitters()) {
        ivec3 lo, hi;
        emitterCellBounds(vPos, vPos, lo, hi);
        uint columns = emitterColumns(lo.x, hi.x);
        for (int z = lo.z; z <= hi.z; ++z) {
            for (int y = lo.y; y <= hi.y; ++y) {
                uint mask = emitterRow(y, z, columns);
                while (mask != 0u) {
                    int x = findLSB(mask);
                    mask &= mask - 1u;
                    uvec2 range = lightList.cellMeta[emitterCellId(ivec3(x, y, z))].xy;
                    total += range.y;
                    cameraRanges[count++] = uvec2(total, range.x + range.y);
                }
            }
        }
    }
    cameraRangeCount = count;
    cameraLightCount = total;
}

uint cameraEmitterAtRank(uint rank) {
    for (uint i = 0u; i < cameraRangeCount; ++i) {
        uvec2 ends = cameraRanges[i];
        if (rank < ends.x) return lightList.compactRawIdx[ends.y - (ends.x - rank)];
    }
    return EMITTER_INVALID_INDEX;
}

float cameraEmitterGeometry(float emitterCos, float d2) {
    return emitterCos * INV_PI / max(d2, 0.35);
}

void evalCameraDirectLight(uint idx, vec3 vPos, float strideWeight, inout vec3 directAxis[6]) {
    SceneLight light = lightList.lights[idx];
    vec3 rawDelta = light.posAndPower.xyz - vPos;
    float rawDist2 = dot(rawDelta, rawDelta);
    float share = localLightWindow(rawDist2, light.posAndPower.w);
    if (share <= 0.0) return;

    uvec4 shape = lightList.shapes[idx];
    if ((shape.x & 0x00FFFFFFu) == 0u) return;
    ivec3 voxel = ivec3(floor(light.posAndPower.xyz));

    // A cube contributes once per front face. Irregular emitters share one
    // centre visibility test across their four surface samples.
    bool cube = (shape.x & EMITTER_CUBE) != 0u;
    uint faces = cube ? frontEmitterFaces(shape.x & 63u, vPos - vec3(voxel)) : 1u;
    vec3 faceEmission = vec3(0.0);
    if (cube) {
        float emitFaceCount = max(float(bitCount(shape.x & 63u)), 1.0);
        float avgUnitEmit = uintBitsToFloat(shape.w);
        faceEmission = ((shape.x & EMITTER_MATERIAL_BIT) != 0u)
            ? (light.colorAndMeta.rgb * (EMISSIVE_SCALE / emitFaceCount))
            : (light.colorAndMeta.rgb * (avgUnitEmit * EMISSIVE_SCALE));
    }
    while (faces != 0u) {
        uint face = uint(findLSB(faces));
        faces &= faces - 1u;
        vec3 delta = rawDelta;
        float d2 = max(rawDist2, 1e-6);
        vec3 faceN = vec3(0.0);
        if (cube) {
            faceN = faceIndexToNormal(face);
            delta = vec3(voxel) + 0.5 + 0.5 * faceN - vPos;
            d2 = dot(delta, delta);
            if (d2 <= 1e-6) continue;
        }
        float dist = sqrt(d2);
        vec3 dir = delta / dist;
        float emitterCos = dot(faceN, -dir);
        if (cube && emitterCos <= 0.0) continue;
        vec3 vis = traceVisibility(vPos, dir, dist);
        if (maxOf(vis) <= 1e-4) continue;
        if (cube) {
            float geom = cameraEmitterGeometry(emitterCos, d2);
            vec3 flux = faceEmission * vis * (geom * share * strideWeight);
            accumulateAxes(dir, flux, directAxis);
            continue;
        }

        ivec2 specSize = textureSize(colortex15, 0);
        vec3 sumFlux = vec3(0.0);
        for (int s = 0; s < 4; ++s) {
            vec2 u = vec2((float(s) + 0.5) * 0.25, fract((float(s) + 0.5) * 0.61803399));
            EmitterSample pt = sampleEmitterPrimitive(shape, vec3(voxel), u);
            if (pt.inverseAreaPdf <= 0.0) continue;
            vec3 sampleDelta = pt.position - vPos;
            float sampleDist2 = dot(sampleDelta, sampleDelta);
            if (sampleDist2 <= 1e-6) continue;
            vec3 sampleDir = sampleDelta * inversesqrt(sampleDist2);
            float sampleCos = abs(dot(pt.normal, -sampleDir));
            if (sampleCos <= 0.0) continue;
            vec3 albedo;
            float emission;
            if (!evaluateEmitterMaterial(pt, specSize, albedo, emission)) continue;
            float geom = cameraEmitterGeometry(sampleCos, sampleDist2);
            sumFlux += albedo * (emission * EMISSIVE_SCALE * geom * pt.inverseAreaPdf * share);
        }
        if (maxOf(sumFlux) > 0.0) {
            accumulateAxes(dir, sumFlux * (vis * (0.25 * strideWeight)), directAxis);
        }
    }
}
#endif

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

    vec3 directAxis[6];
    for (int a = 0; a < 6; ++a) directAxis[a] = vec3(0.0);

    #ifdef DIFFUSE_PATH_TRACING
        TraceHit hit = traceScene(vec3(0.0), direction, 1.0, true);
        vec3 gi = vec3(0.0);
        vec3 bounce = vec3(0.0);
        if (hit.hit ? hit.dist > 0.0 : !hit.exitedGrid) {
            bounce = sampleSurfaceCache(hit.worldPos, hit.hit ? hit.normal : -direction,
                                        sharcPositionSeed(hit.worldPos), false, hit.hit);
        }
        if (hit.hit) {
            vec3 emitted = lumHitEmission(hit);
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

        vec3 vPos = worldToVoxelPos(vec3(0.0));
        if (index == 0u) gatherCameraEmitters(vPos);
        barrier();
        if (cameraLightCount > 0u) {
            uint nCand = min(cameraLightCount, 256u);
            float stride = float(cameraLightCount) / float(nCand);
            for (uint i = index; i < nCand; i += gl_WorkGroupSize.x) {
                uint rank = min(uint(float(i) * stride), cameraLightCount - 1u);
                uint raw = cameraEmitterAtRank(rank);
                if (raw != EMITTER_INVALID_INDEX) evalCameraDirectLight(raw, vPos, stride, directAxis);
            }
        }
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
    }

    // Reduce thread-local direct emitter contributions into the 6 axes.
    for (int a = 0; a < 6; ++a) {
        reduceBuf[index] = directAxis[a];
        barrier();
        if (index == uint(a)) {
            vec3 directSum = vec3(0.0);
            for (uint t = 0u; t < gl_WorkGroupSize.x; ++t) directSum += reduceBuf[t];
            if (!any(isnan(directSum)) && !any(isinf(directSum))) {
                handIrr += min(max(directSum, vec3(0.0)), vec3(16.0));
            }
        }
        barrier();
    }

    if (index < 6u) {
        imageStore(exposureImg, irradianceCoord(int(index), 0), vec4(skyIrr, skyVis));
        imageStore(exposureImg, irradianceCoord(int(index), 1), vec4(openIrr, 1.0));
        imageStore(exposureImg, irradianceCoord(int(index), 2), vec4(handIrr, 1.0));
    }

    // Clear per-frame sampling queues after prepare4 consumed them and before
    // this frame's deferred passes enqueue the next batch.
    barrier();
    lumResetSamplingQueuesAt(index, gl_WorkGroupSize.x);
}
