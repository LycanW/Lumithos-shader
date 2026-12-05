#version 430 compatibility

// Trace against the published table, including recursive bounces and neighbor reads.
// prepare4 publishes the completed lighting updates before shading.
#include "/lib/EmitterSampling.glsl"
#include "/lib/SkyShadow.glsl"
#include "/lib/RadianceCache.glsl"

layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(2048, 1, 1); // 2048 * 64 = 131,072 = SC_TOTAL_SLOTS / 2

vec3 sampleCacheBounce(vec3 rayOrig, vec3 surfaceNormal, vec3 rayDir, vec3 lightDir, vec3 directCol) {
    TraceHit hit = traceScene(rayOrig, rayDir, RC_MAX_STEPS, 1.0, true);
    vec3 incoming;
    if (hit.hit) {
        incoming = indirectHitEmission(hit, rayOrig, surfaceNormal);
        float NdotL = max(dot(hit.normal, lightDir), 0.0);
        vec3 direct = vec3(0.0);
        if (NdotL > 0.0) {
            vec3 vis = sampleShadowFastRay(hit.worldPos, hit.normal, rayDir);
            direct = directCol * (NdotL * vis);
        }
        vec3 bounce = queryRadianceCache(hit.worldPos, hit.normal, 1u, false);
        incoming += secondaryHitLighting(hit, rayDir, lightDir, direct, bounce, false);
    } else if (hit.exitedGrid) {
        incoming = evalSky(rayDir, false);
    } else {
        incoming = queryRadianceCache(hit.worldPos, -rayDir, 1u, false);
    }
    incoming *= hit.throughput;
    if (any(isnan(incoming)) || any(isinf(incoming))) return vec3(0.0);
    return clamp(incoming, vec3(0.0), vec3(16.0));
}

void main() {
    uint slot = gl_GlobalInvocationID.x * 2u + (uint(frameCounter) & 1u);
    if (slot >= SC_TOTAL_SLOTS) return;

    uint key = scTable.entries[slot].key;
    if (key == 0u) return;

    uint meta  = scTable.entries[slot].meta;
    uint currF = scCurrFrame14();
    uint lastF = (meta >> 10u) & 16383u;
    uint frameAge = (currF - lastF) & 16383u;

    if (frameAge > SC_ACTIVE_WINDOW) return;

    ivec3 modCell;
    uint faceIdx, lod;
    scUnpackKey(key, modCell, faceIdx, lod);
    if (faceIdx >= 6u) return;

    uint accum = meta & 1023u;

    // 3D spatial lattice refresh cadence (zero hash-stagger overlap):
    // - Freshly allocated patches (< SC_WARMUP_SAMPLES): warm up every 2 frames!
    // - Mature patches: lod 0 (0.5m) every 4 frames, lod 1 (1m) every 8 frames, lod 2/3 (2m/4m) every 16 frames!
    uint halfFrame = uint(frameCounter) >> 1u;
    uint lattice = uint(modCell.x + modCell.y * 2 + modCell.z * 3);
    if (accum >= SC_WARMUP_SAMPLES) {
        if (lod == 0u) {
            if (((lattice + halfFrame) & 1u) != 0u) return;
        } else if (lod == 1u) {
            if (((lattice + halfFrame) & 3u) != 0u) return;
        } else {
            if (((lattice + halfFrame) & 7u) != 0u) return;
        }
    }

    vec3 faceNormal, T, B;
    scFaceBasis(faceIdx, faceNormal, T, B);
    float cSize = scCellSize(lod);

    vec3 patchWorld = scCellCenter(modCell, lod);

    // Drop patches that drifted far outside our 160x96x160 voxel horizon.
    if (max(abs(patchWorld.x), abs(patchWorld.z)) > 110.0 || abs(patchWorld.y) > 72.0) {
        return;
    }

    // 3D spatiotemporal blue noise indexed by absolute cell coordinate & per-LOD update step.
    uint periodShift = (accum < SC_WARMUP_SAMPLES) ? 1u : (lod == 0u ? 2u : (lod == 1u ? 3u : 4u));
    uint updateSeq = uint(frameCounter) >> periodShift;
    vec3 uDir3 = stbn3D(modCell, updateSeq, faceIdx);
    vec3 uNee3 = stbn3D(modCell, updateSeq, faceIdx + 12u);

    vec3 surfaceNormal;
    vec3 rayOrig = scSurfaceOrigin(slot, patchWorld, surfaceNormal);

    bool useNEE = (lightList.lightCount > 0u);

    // Keep ordinary lights on one NEE draw; average four draws of the
    // material-light part to suppress rare bright cache updates.
    vec2 surfaceRandom = stbn3D(modCell, updateSeq, faceIdx + 18u).xy;
    vec3 firstDir = surfaceNormal;
    bool firstMaterial = false;
    vec3 first = useNEE ? sampleDirectLightsNEE(rayOrig, surfaceNormal, 24,
                                                 uNee3.xy, surfaceRandom, firstDir, firstMaterial) : vec3(0.0);
    if (any(isnan(first)) || any(isinf(first))) first = vec3(0.0);
    first = max(first, vec3(0.0));
    vec3 ordinaryRad = firstMaterial ? vec3(0.0) : min(first, vec3(16.0));
    vec3 ordinaryGuide = firstMaterial ? vec3(0.0) : firstDir * luma(ordinaryRad);
    vec3 materialSum = firstMaterial ? first : vec3(0.0);
    vec3 materialGuide = firstMaterial ? firstDir * luma(first) : vec3(0.0);
    const int materialSamples = 4;
    if (lightList.hasMaterialLight != 0u) {
        // Draw from the original light distribution, counting ordinary/occluded
        // choices as zero; conditional resampling would bias the material energy.
        for (int i = 1; i < materialSamples; ++i) {
            vec2 lightUV = fract(uNee3.xy + vec2(float(i) * 0.25, float((i * 3) % 4) * 0.25));
            vec2 faceUV = fract(surfaceRandom + float(i) * vec2(0.754877666, 0.569840296));
            vec3 drawDir = surfaceNormal;
            bool material = false;
            vec3 draw = sampleDirectLightsNEE(rayOrig, surfaceNormal, 24,
                                               lightUV, faceUV, drawDir, material);
            if (!material || any(isnan(draw)) || any(isinf(draw))) continue;
            draw = max(draw, vec3(0.0));
            materialSum += draw;
            materialGuide += drawDir * luma(draw);
        }
    }
    vec3 rawMaterial = materialSum / float(materialSamples);
    vec3 materialRad = min(rawMaterial, vec3(16.0));
    materialGuide *= luma(materialRad) / max(luma(rawMaterial), 1e-8);
    vec3 neeRad = ordinaryRad + materialRad;
    vec3 neeGuide = ordinaryGuide + materialGuide / float(materialSamples);

    // A single emissive texel hit can otherwise dominate a newly published patch.
    // Rotate the stratified directions together with the patch's existing STBN sample.
    const int bounceSamples = 8;
    vec3 indRad = vec3(0.0);
    vec3 indGuide = vec3(0.0);
    vec3 lightDir  = getShadowLightDir();
    vec3 directCol = getDirectLightColor();
    for (int i = 0; i < bounceSamples; ++i) {
        vec2 offset = vec2(float(i) / float(bounceSamples), float(sobolDim1_8(uint(i))) / 256.0);
        vec3 rayDir = sampleCosineHemisphere(surfaceNormal, fract(uDir3.xy + offset));
        vec3 incoming = sampleCacheBounce(rayOrig, surfaceNormal, rayDir, lightDir, directCol);
        indRad += incoming;
        indGuide += rayDir * luma(incoming);
    }
    indRad /= float(bounceSamples);
    indGuide /= float(bounceSamples);

    // Decode previous full-RGB irradiance + dominant incoming guide direction.
    uvec2 prevPack = scTable.entries[slot].rad;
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

    uint pair = gl_GlobalInvocationID.x;
    scWork.words[2u * pair] = scPackMeta(uint(round(nextAccum)), lastF, nextGuideUV);
    scWork.words[2u * pair + 1u] = packHalf2x16(nextRad.rg);
    scWork.words[SC_TOTAL_SLOTS + pair] = packHalf2x16(vec2(nextRad.b, nextRho));
}
