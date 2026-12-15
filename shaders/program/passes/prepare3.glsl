
// Trace against the published table, including recursive bounces and neighbor reads.
// prepare4 publishes the completed lighting updates before shading.
#include "/lib/EmitterSampling.glsl"
#include "/lib/HitLighting.glsl"
#include "/lib/RadianceCache.glsl"

layout(local_size_x = 64) in;
// Fixed dispatch covers the full queue. A shader storage barrier suffices
// even on Iris versions that do not synchronize indirect command reads.
const ivec3 workGroups = ivec3(16384, 1, 1); // 131072 pairs / 8 surfaces per group
const uint bounceSamples = 8u;
shared vec3 radiance[64];
shared vec3 moment[64];

vec3 sampleCacheBounce(vec3 rayOrig, vec3 surfaceNormal, vec3 rayDir, vec3 lightDir, vec3 directCol) {
    TraceHit hit = traceScene(rayOrig, rayDir, RC_MAX_STEPS, 1.0, true);
    vec3 incoming;
    if (hit.hit) {
        vec3 emitted = indirectHitEmission(hit, rayOrig, surfaceNormal);
        vec3 direct = evaluateHitDirect(hit, rayDir, lightDir, true, directCol);
        vec3 bounce = readRadianceCache(hit.worldPos, hit.normal);
        incoming = evaluateDiffuseHit(hit, rayDir, emitted, lightDir, direct, bounce);
    } else if (hit.exitedGrid) {
        incoming = evalSky(rayDir, false);
    } else {
        incoming = readRadianceCache(hit.worldPos, -rayDir);
    }
    incoming *= hit.throughput;
    if (any(isnan(incoming)) || any(isinf(incoming))) return vec3(0.0);
    return clamp(incoming, vec3(0.0), vec3(16.0));
}

void main() {
    uint count = scCache.updateCount;
    uint first = gl_WorkGroupID.x * (gl_WorkGroupSize.x / bounceSamples);
    if (first >= count) return; // Uniform across the workgroup.

    uint idx = gl_LocalInvocationIndex;
    uint lane = idx % bounceSamples;
    uint ticket = first + idx / bounceSamples;
    // In the partial group, padding lanes reach the barrier without tracing.
    uint pair = scCache.updatePairs[min(ticket, count - 1u)];
    uint slot = scUpdateSlot(pair);
    uint meta = scReadMeta(slot);
    uint accum = meta & 1023u;
    ivec3 modCell;
    uint faceIdx, lod;
    scUnpackKey(scReadKey(slot), modCell, faceIdx, lod);

    vec3 patchWorld = scCellCenter(modCell, lod);

    // 3D spatiotemporal blue noise indexed by absolute cell coordinate & per-LOD update step.
    uint periodShift = (accum < SC_WARMUP_SAMPLES) ? 1u : (lod == 0u ? 2u : (lod == 1u ? 3u : 4u));
    uint updateSeq = uint(frameCounter) >> periodShift;
    vec3 uDir3 = stbn3D(modCell, updateSeq, faceIdx);

    vec3 surfaceNormal;
    vec3 rayOrig = scSurfaceOrigin(slot, patchWorld, surfaceNormal);

    if (ticket < count) {
        vec2 offset = vec2(float(lane) / float(bounceSamples), float(sobolDim1_8(lane)) / 256.0);
        vec3 rayDir = sampleCosineHemisphere(surfaceNormal, fract(uDir3.xy + offset));
        vec3 incoming = sampleCacheBounce(rayOrig, surfaceNormal, rayDir, getShadowLightDir(), getDirectLightColor());
        radiance[idx] = incoming;
        moment[idx] = rayDir * luma(incoming);
    }
    barrier();
    if (lane != 0u || ticket >= count) return;

    // Preserve the serial summation order and run the rest once per surface.
    vec3 indRad = vec3(0.0), indGuide = vec3(0.0);
    for (uint j = 0u; j < bounceSamples; ++j) {
        indRad += radiance[idx + j];
        indGuide += moment[idx + j];
    }
    vec3 faceNormal, T, B;
    scFaceBasis(faceIdx, faceNormal, T, B);
    float cSize = scCellSize(lod);
    vec3 uNee3 = stbn3D(modCell, updateSeq, faceIdx + 12u);
    // Count ordinary lights only on the first draw. Material lights use all
    // four draws from the original distribution (including zero-valued draws).
    const int materialSamples = 4;
    int draws = lightList.hasMaterialLight != 0u ? materialSamples : 1;
    vec3 ordinaryRad = vec3(0.0), ordinaryGuide = vec3(0.0);
    vec3 materialSum = vec3(0.0), materialGuide = vec3(0.0);
    vec2 surfaceRandom = stbn3D(modCell, updateSeq, faceIdx + 18u).xy;
    if (hasEmitterCandidates()) {
        for (int i = 0; i < draws; ++i) {
            vec2 lightUV = uNee3.xy;
            vec2 faceUV = surfaceRandom;
            if (i > 0) {
                lightUV = fract(lightUV + vec2(float(i) * 0.25, float((i * 3) % 4) * 0.25));
                faceUV = fract(faceUV + float(i) * vec2(0.754877666, 0.569840296));
            }
            vec3 drawDir;
            bool material;
            vec3 draw = sampleDirectLightsNEE(rayOrig, surfaceNormal, 24, lightUV, faceUV, drawDir, material);
            if (any(isnan(draw)) || any(isinf(draw))) continue;
            draw = max(draw, vec3(0.0));
            if (material) {
                materialSum += draw;
                materialGuide += drawDir * luma(draw);
            } else if (i == 0) {
                ordinaryRad = min(draw, vec3(16.0));
                ordinaryGuide = drawDir * luma(ordinaryRad);
            }
        }
    }
    vec3 rawMaterial = materialSum / float(materialSamples);
    vec3 materialRad = min(rawMaterial, vec3(16.0));
    materialGuide *= luma(materialRad) / max(luma(rawMaterial), 1e-8);
    vec3 neeRad = ordinaryRad + materialRad;
    vec3 neeGuide = ordinaryGuide + materialGuide / float(materialSamples);

    indRad /= float(bounceSamples);
    indGuide /= float(bounceSamples);

    // Decode previous full-RGB irradiance + dominant incoming guide direction.
    uvec2 prevPack = scReadRad(slot);
    vec2 pRG = unpackHalf2x16(prevPack.x);
    vec2 pBG = unpackHalf2x16(prevPack.y);
    vec3 prevRad = (accum > 0u) ? max(vec3(pRG, pBG.x), vec3(0.0)) : vec3(0.0);
    float prevRho = (accum > 0u) ? saturate(pBG.y) : 0.0;
    if (any(isnan(prevRad)) || any(isinf(prevRad))) { prevRad = vec3(0.0); prevRho = 0.0; accum = 0u; }
    vec3 prevGuideDir = (accum > 0u) ? scUnpackGuideDir((meta >> 24u) & 255u, faceIdx) : faceNormal;

    // Coplanar 4-neighbor same-face relaxation for blue-noise cancellation along walls/floors (0 cross-wall bleed!).
    ivec3 ax0 = ivec3(round(T));
    ivec3 ax1 = ivec3(round(B));
    const ivec2 offs2[4] = ivec2[4](ivec2(1, 0), ivec2(-1, 0), ivec2(0, 1), ivec2(0, -1));
    ivec3 baseBlock = cameraPositionInt + ivec3(floor(rayOrig + cameraPositionFract));
    vec3 nbrRad = vec3(0.0);
    float nbrW  = 0.0;

    for (int k = 0; k < 4; ++k) {
        ivec3 nc = (modCell + ax0 * offs2[k].x + ax1 * offs2[k].y) & 511;
        if (lod <= 1u) {
            vec3 nWorld = rayOrig + T * (float(offs2[k].x) * cSize) + B * (float(offs2[k].y) * cSize);
            ivec3 nBlock = cameraPositionInt + ivec3(floor(nWorld + cameraPositionFract));
            if (!scCellVisibleFromBase(baseBlock, nBlock, lod)) continue;
        }
        vec3 nr;
        uint nAcc, nGUV;
        float nRho;
        if (scReadSlot(scPackKey(nc, faceIdx, lod), nr, nAcc, nGUV, nRho) && nAcc >= 4u) {
            float nw = min(float(nAcc), 16.0) * (1.0 / 16.0);
            nbrRad += nr * nw;
            nbrW   += nw;
        }
    }
    vec3 nbrMean = (nbrW > 0.25) ? (nbrRad / nbrW) : prevRad;

    vec3 currRad = indRad + neeRad;

    // Gentle firefly guard on extreme outliers (only after warm-up).
    float prevLuma = luma(prevRad);
    float currLuma = luma(currRad);
    vec3 sampleVec = indGuide + neeGuide;
    if (accum >= 6u && prevLuma > 1e-5) {
        float refL = max(prevLuma, luma(nbrMean));
        float maxL = max(refL * 4.5 + 0.5, 1.0);
        if (currLuma > maxL) {
            float s = maxL / currLuma;
            currRad *= s;
            sampleVec *= s;
        }
    }

    float maxAccum = (lod == 0u) ? SC_MAX_ACCUM_NEAR : ((lod == 1u) ? SC_MAX_ACCUM_MID : SC_MAX_ACCUM_FAR);
    float nextAccum = min(float(accum) + 1.0, maxAccum);
    float blend = 1.0 / nextAccum;

    vec3 nextRad = mix(prevRad, currRad, blend);
    if (nbrW > 0.25) {
        float diffBlend = (accum < 8u) ? 0.22 : ((lod == 0u) ? 0.05 : 0.03);
        nextRad = mix(nextRad, nbrMean, diffBlend);
    }

    // Update surface-hemisphere dominant light vector for native vMF Path Guiding (zero L1 SH!).
    vec3 prevVec = prevGuideDir * (prevRho * max(prevLuma, 1e-4));
    vec3 nextVec = mix(prevVec, sampleVec, blend);
    float nextLuma = max(luma(nextRad), 1e-5);
    float vecLen = length(nextVec);
    vec3 nextGuideDir = (vecLen > 1e-5) ? (nextVec / vecLen) : faceNormal;
    if (dot(nextGuideDir, faceNormal) < 0.05) {
        nextGuideDir = normalize(nextGuideDir + faceNormal * 0.25);
    }
    float nextRho = saturate(vecLen / nextLuma);
    uint nextGuideUV = scPackGuideUV(nextGuideDir, faceIdx);

    scStageLighting(pair, scPackMeta(uint(round(nextAccum)), scLastFrame(meta), nextGuideUV),
                    uvec2(packHalf2x16(nextRad.rg), packHalf2x16(vec2(nextRad.b, nextRho))));
}
