
#include "/fx/lib/Atmosphere.glsl"
#include "/lib/EmitterSampling.glsl"
#include "/fx/lib/SkyShadow.glsl"
#include "/lib/RadianceCache.glsl"

layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(1, 1, 1);

uniform ivec2 eyeBrightness;
layout(rgba16f) uniform writeonly image2D handSkyIrradianceImg;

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
void evalCameraDirectLight(uint idx, vec3 vPos, float strideWeight, inout vec3 directAxis[6]) {
    SceneLight light = lightList.lights[idx];
    vec3 rawDelta = light.posAndPower.xyz - vPos;
    float rawDist2 = dot(rawDelta, rawDelta);
    float share = localLightWindow(rawDist2, light.posAndPower.w);
    if (share <= 0.0) return;

    uvec2 shape = lightList.shapes[idx];
    if (shape.x == 0u) return;
    ivec3 voxel = ivec3(floor(light.posAndPower.xyz));

    if ((shape.x & EMITTER_CUBE) != 0u) {
        uint faces = frontEmitterFaces(shape.x, vPos - vec3(voxel));
        if (faces == 0u) return;
        float emitFaceCount = max(float(bitCount(shape.x & 63u)), 1.0);
        vec3 faceEmission = (shape.y == 1u)
            ? (light.colorAndMeta.rgb * (light.posAndPower.w * EMISSIVE_SCALE / emitFaceCount))
            : (light.colorAndMeta.rgb * (light.posAndPower.w * EMISSIVE_SCALE));
        while (faces != 0u) {
            uint f = uint(findLSB(faces));
            faces &= faces - 1u;
            vec3 faceN = faceIndexToNormal(f);
            vec3 pt = vec3(voxel) + 0.5 + 0.5 * faceN;
            vec3 delta = pt - vPos;
            float d2 = dot(delta, delta);
            if (d2 <= 1e-6) continue;
            float dist = sqrt(d2);
            vec3 dir = delta / dist;
            float emitterCos = dot(faceN, -dir);
            if (emitterCos <= 0.0) continue;
            vec3 vis = traceVisibility(vPos, dir, dist);
            if (maxOf(vis) <= 1e-4) continue;
            float geom = emitterCos * INV_PI / max(d2, 0.35);
            vec3 flux = faceEmission * vis * (geom * share * strideWeight);
            accumulateAxes(dir, flux, directAxis);
        }
    } else {
        float dCen = sqrt(max(rawDist2, 1e-6));
        vec3 cenDir = rawDelta / dCen;
        vec3 vis = traceVisibility(vPos, cenDir, dCen);
        if (maxOf(vis) <= 1e-4) return;

        ivec2 specSize = textureSize(colortex15, 0);
        vec3 sumFlux = vec3(0.0);
        for (int s = 0; s < 4; ++s) {
            vec2 u = vec2((float(s) + 0.5) * 0.25, fract((float(s) + 0.5) * 0.61803399));
            EmitterSample pt = sampleEmitterSurface(idx, voxel, vPos, u);
            if (pt.inverseAreaPdf <= 0.0) continue;
            vec3 delta = pt.position - vPos;
            float d2 = dot(delta, delta);
            if (d2 <= 1e-6) continue;
            vec3 dir = delta * inversesqrt(d2);
            float emitterCos = abs(dot(pt.normal, -dir));
            if (emitterCos <= 0.0) continue;
            vec4 tex = textureLod(colortex14, pt.uv, 1.0);
            if (tex.a < 0.1) continue;
            vec3 albedo = srgbToLinear(tex.rgb * pt.tint);
            ivec2 specPixel = clamp(ivec2(pt.uv * vec2(specSize)), ivec2(0), specSize - 1);
            vec2 spec = texelFetch(colortex15, specPixel, 0).ga;
            float coverage = pt.translucent ? tex.a : 1.0;
            float emission = surfaceEmission(decodeLabPBREmission(spec.y), pt.blockEmission * coverage, spec.x, albedo);
            if (emission <= 0.0 || maxOf(albedo) <= 0.0) continue;
            float geom = emitterCos * INV_PI / max(d2, 0.35);
            sumFlux += albedo * (emission * EMISSIVE_SCALE * geom * pt.inverseAreaPdf * share);
        }
        if (maxOf(sumFlux) > 0.0) {
            accumulateAxes(cenDir, sumFlux * (vis * (0.25 * strideWeight)), directAxis);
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
    openSky[index] = evalSky(direction, false);
    skyRadiance[index] = vec4(0.0);
    handRadiance[index] = vec3(0.0);

    vec3 directAxis[6];
    for (int a = 0; a < 6; ++a) directAxis[a] = vec3(0.0);

    #ifdef DIFFUSE_PATH_TRACING
        TraceHit hit = traceScene(vec3(0.0), direction, DIFFUSE_MAX_STEPS, 1.0, true);
        vec3 gi = vec3(0.0);
        if (hit.hit) {
            gi += indirectHitEmission(hit, vec3(0.0), direction);
            vec3 lightDir = getShadowLightDir();
            float NdotL = max(dot(hit.normal, lightDir), 0.0);
            vec3 direct = vec3(0.0);
            if (NdotL > 0.0) {
                vec3 vis = sampleShadowFastRay(hit.worldPos, hit.normal, direction);
                direct = getDirectLightColor() * (NdotL * vis);
            }
            vec3 bounce = (hit.dist > 0.0) ? queryRadianceCache(hit.worldPos, hit.normal, 0u, false) : vec3(0.0);
            gi += secondaryHitLighting(hit, direction, lightDir, direct, bounce, false);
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
            gi = queryRadianceCache(hit.worldPos, -direction, 0u, false) * hit.throughput;
        }
        if (any(isnan(gi)) || any(isinf(gi))) gi = vec3(0.0);
        handRadiance[index] = clamp(gi, vec3(0.0), vec3(16.0));

        // Deterministic direct illumination from nearby local emitters around the camera.
        if (lightList.lightCount > 0u) {
            vec3 vPos = worldToVoxelPos(vec3(0.0));
            if (inVoxelBounds(ivec3(floor(vPos)))) {
                ivec3 c0 = ivec3(floor((vPos - 16.0) * (1.0 / 32.0)));
                uint cIdxs[8];
                uint cCounts[8];
                uint localTotal = 0u;
                int nCells = 0;
                for (int dz = 0; dz < 2; ++dz) {
                    int cz = c0.z + dz;
                    if (cz < 0 || cz >= LIGHT_CELL_XZ) continue;
                    for (int dy = 0; dy < 2; ++dy) {
                        int cy = c0.y + dy;
                        if (cy < 0 || cy >= LIGHT_CELL_Y) continue;
                        for (int dx = 0; dx < 2; ++dx) {
                            int cx = c0.x + dx;
                            if (cx < 0 || cx >= LIGHT_CELL_XZ) continue;
                            uint ci = uint(cx + cz * LIGHT_CELL_XZ + cy * (LIGHT_CELL_XZ * LIGHT_CELL_XZ));
                            uint rawCnt = lightList.cellCount[ci];
                            if (rawCnt > 0u) {
                                uint cnt = min(rawCnt, LIGHT_CELL_CAP);
                                cIdxs[nCells] = ci;
                                cCounts[nCells] = cnt;
                                localTotal += cnt;
                                ++nCells;
                            }
                        }
                    }
                }
                if (localTotal > 0u) {
                    uint nCand = min(localTotal, 256u);
                    float stride = float(localTotal) / float(nCand);
                    for (uint i = index; i < nCand; i += gl_WorkGroupSize.x) {
                        uint target = min(uint(float(i) * stride), localTotal - 1u);
                        uint idx = 0u;
                        uint rem = target;
                        for (int c = 0; c < nCells; ++c) {
                            if (rem < cCounts[c]) {
                                idx = lightList.cellLights[cIdxs[c] * LIGHT_CELL_CAP + rem];
                                break;
                            }
                            rem -= cCounts[c];
                        }
                        evalCameraDirectLight(idx, vPos, stride, directAxis);
                    }
                }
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
        imageStore(handSkyIrradianceImg, ivec2(index, 0), vec4(skyIrr, skyVis));
        imageStore(handSkyIrradianceImg, ivec2(index, 1), vec4(openIrr, 1.0));
        imageStore(handSkyIrradianceImg, ivec2(index, 2), vec4(handIrr, 1.0));
    }
}
