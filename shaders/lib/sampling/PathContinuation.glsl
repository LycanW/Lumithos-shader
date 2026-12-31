#ifndef LIB_LUMISTRAL_PATH_GLSL
#define LIB_LUMISTRAL_PATH_GLSL

#include "/lib/core/Color.glsl"
#include "/lib/sampling/Distributions.glsl"
#include "/lib/surface/GGX.glsl"
#include "/lib/surface/GBuffer.glsl"
#include "/lib/surface/LabPBR.glsl"

#include "/lib/sampling/LightSampling.glsl"
#include "/lib/cache/RadianceCache.glsl"

const float LUM_SUN_SOLID_ANGLE = 1.3273229e-4; // 2*pi*(1 - cos(0.0065))
const float LUM_SUN_COS_MAX     = 0.999978875;  // cos(0.0065)

LumSurface lumSurfaceFromHit(TraceHit hit) {
    LumSurface s;
    s.albedo = max(hit.albedo, vec3(0.0));
    s.n = hit.normal;
    s.geometric = hit.normal;
    s.rough = clamp(hit.roughness, 0.0, 1.0);
    s.f0Raw = hit.f0;
    s.metal = isLabPBRMetal(hit.f0) ? 1.0 : 0.0;
    s.f0 = evalLabPBRF0(hit.f0, s.albedo);
    s.ao = 1.0;
    s.emission = lumHitEmission(hit);
    return s;
}

LumSurface lumSurfaceFromGBuffer(GBufferMat mat) {
    LumSurface s;
    s.albedo = max(mat.albedo, vec3(0.0));
    s.n = mat.shadeNormal;
    s.geometric = mat.geoNormal;
    s.rough = clamp(mat.roughness, 0.0, 1.0);
    s.f0Raw = mat.f0;
    s.metal = isLabPBRMetal(mat.f0) ? 1.0 : 0.0;
    s.f0 = evalLabPBRF0(mat.f0, s.albedo);
    s.ao = mat.ao;
    s.emission = mat.albedo * (mat.emission * EMISSIVE_SCALE);
    return s;
}

float lumSpecBranchProb(LumSurface s, float nv) {
    if (s.metal >= 0.999) return 1.0;
    vec3 envF = evalEnvBRDF(s.f0, nv, s.rough);
    float specW = luma(envF);
    float diffW = (1.0 - s.metal) * luma(s.albedo * max(vec3(0.0), 1.0 - envF));
    float minSpec = mix(0.15, 0.22, smoothstep(0.15, 0.65, s.rough));
    return clamp(specW / max(specW + diffW, 1e-5), minSpec, 0.95);
}

void lumVertexBranches(LumSurface s, float nv, uint pgRoot, float pgAlpha, float depth,
                       out float pSpecBr, out float pCosBr, out float pGuideBr) {
    float pSpec = lumSpecBranchProb(s, nv);
    float pDiffShare = 1.0 - pSpec;
    bool wantsGuide = (pDiffShare > 0.02) || (s.rough > 0.35);
    float guideFromDiff = (pgRoot > 0u) ? (pDiffShare * pgAlpha) : 0.0;
    float specFloor = (s.metal >= 0.999) ? 0.40 : 0.15;
    float guideFromSpec = (pgRoot > 0u && depth <= 1.0)
        ? (max(pSpec - specFloor, 0.0) * pgAlpha * 0.65 * smoothstep(0.35, 0.70, s.rough))
        : 0.0;
    if (!wantsGuide && depth > 1.0) { guideFromDiff = 0.0; guideFromSpec = 0.0; }
    pGuideBr = guideFromDiff + guideFromSpec;
    pSpecBr = pSpec - guideFromSpec;
    pCosBr = max(0.0, 1.0 - pSpecBr - pGuideBr);
}

TraceHit lumTraceFromOrigin(vec3 origin, vec3 dir) {
    return traceScene(origin, dir, LUM_CONNECTION_LOD, true, false);
}

TraceHit lumTraceFrom(vec3 x, vec3 ng, vec3 dir) {
    return lumTraceFromOrigin(lumRayOrigin(x, ng), dir);
}

// Output radiance of a hit surface's own emission (without any spatial share).
vec3 lumHitEmissionWorld(TraceHit hit) {
    return lumHitEmission(hit);
}

// One local-emitter NEE sample at a vertex (ungated; caller already chose branch).
void lumEvalLocalNee(LumSurface s, vec3 vPos, vec3 ng, vec3 n, vec3 V,
                     uint slotIdx, uint gCount, float pNee,
                     uint pgSlot, uint pgFace, uint pgRoot, float pgAlpha,
                     float pSpecBr, float pCosBr, float pGuideBr,
                     inout uint rng, out vec3 outDiff, out vec3 outSpec,
                     out bool outValid) {
    outDiff = vec3(0.0); outSpec = vec3(0.0); outValid = false;
    if (gCount == 0u || pNee <= 0.0) return;
    uint raw; float pmf;
    if (!lumSampleO1(slotIdx, gCount, lumRand(rng), raw, pmf)) return;
    vec3 emitRgb, lDir; float r2, cosY, invAreaPdf;
    vec2 uSurf = vec2(lumRand(rng), lumRand(rng));
    if (!lumSampleEmitterPoint(raw, vPos, n, uSurf, emitRgb, lDir, r2, cosY, invAreaPdf)) return;
    float nl = dot(n, lDir);
    if (nl <= 0.0 || dot(ng, lDir) <= 0.0) return;
    float nv = max(dot(n, V), 1e-4);
    float alpha = max(s.rough * s.rough, 0.004);
    float qArea = (pNee * pmf) / max(invAreaPdf, 1e-20);
    float qSolid = qArea * (r2 / max(cosY, 1e-6));
    float pCosNee = nl * INV_PI;
    float pGgxNee = 0.0;
    if (pSpecBr > 0.0) {
        vec3 H = normalize(V + lDir);
        pGgxNee = lumPdfBoundedVNDF(nv, saturate(dot(n, H)), alpha);
    }
    float pGuideNee = (pGuideBr > 0.0) ? lumPgEvalQuad8Pdf(pgSlot, pgFace, pgRoot, lDir) : 0.0;
    float pContNee = pSpecBr * pGgxNee + pCosBr * pCosNee + pGuideBr * pGuideNee;
    float misW = lumMisPowerWeight(qSolid, pContNee);
    vec3 fDiff, fSpec;
    lumEvalPbrBrdfSplit(s, V, n, lDir, alpha, fDiff, fSpec);
    vec3 wEmit = emitRgb * (misW / max(qSolid, 1e-20));
    outDiff = fDiff * wEmit;
    outSpec = fSpec * wEmit;
    outValid = true;
}

// One sun-disc NEE sample at a bounce vertex (ungated by caller).
void lumEvalSunNee(LumSurface s, vec3 vPos, vec3 ng, vec3 n, vec3 V, float pSun,
                   uint pgSlot, uint pgFace, uint pgRoot, float pgAlpha,
                   float pSpecBr, float pCosBr, float pGuideBr,
                   inout uint rng, out vec3 outDiff, out vec3 outSpec) {
    outDiff = vec3(0.0); outSpec = vec3(0.0);
    vec3 sun = getShadowLightDir();
    vec3 energy = getDirectLightColor();
    if (pSun <= 0.0 || maxOf(energy) <= 1e-5) return;
    vec2 uSun = vec2(lumRand(rng), lumRand(rng));
    vec3 sDir = lumSampleSunDisc(sun, uSun, 0.0065);
    if (dot(n, sDir) <= 0.0 || dot(ng, sDir) <= 0.0) return;
    // Use the shadow map path for sun visibility: voxel-grid visibility treats
    // leaving the 88-block grid before tMax as occluded.
    vec3 shVis = sampleShadowFastRay(voxelToWorldPos(vPos), ng, -V);
    if (maxOf(shVis) <= 1e-4) return;
    float nlS = dot(n, sDir);
    float nv = max(dot(n, V), 1e-4);
    float alpha = max(s.rough * s.rough, 0.004);
    float pCosS = nlS * INV_PI;
    float pGgxS = 0.0;
    if (pSpecBr > 0.0) {
        vec3 H = normalize(V + sDir);
        pGgxS = lumPdfBoundedVNDF(nv, saturate(dot(n, H)), alpha);
    }
    float pGuideS = (pGuideBr > 0.0) ? lumPgEvalQuad8Pdf(pgSlot, pgFace, pgRoot, sDir) : 0.0;
    float pContS = pSpecBr * pGgxS + pCosBr * pCosS + pGuideBr * pGuideS;
    float misSun = lumMisPowerWeight(pSun / LUM_SUN_SOLID_ANGLE, pContS);
    vec3 sDiff, sSpec;
    lumEvalPbrBrdfSplit(s, V, n, sDir, alpha, sDiff, sSpec);
    vec3 w = energy * shVis * (misSun / max(pSun, 1e-8));
    outDiff = w * sDiff;
    outSpec = w * sSpec;
}

// Sample one continuation direction from cosine / GGX / guide mixture.
// irradianceMode: cosine-only + guide (no specular branch), PDF in solid angle.
bool lumSampleContinuation(LumSurface s, vec3 n, vec3 V, float alpha,
                           uint pgSlot, uint pgFace, uint pgRoot, float pgAlpha,
                           float pSpecBr, float pCosBr, float pGuideBr,
                           inout uint rng, out vec3 w, out float outPCont,
                           out vec3 outFDiff, out vec3 outFSpec, out float outPCos, out uint outBranch) {
    outPCont = 0.0; outPCos = 0.0; outFDiff = vec3(0.0); outFSpec = vec3(0.0); outBranch = 2u;
    vec2 uDir = vec2(lumRand(rng), lumRand(rng));
    float uBranch = lumRand(rng);
    float pGuideW = 0.0;
    if (pGuideBr > 0.0 && uBranch < pGuideBr) {
        w = lumPgSampleQuad8(pgSlot, pgFace, pgRoot, lumRand(rng), uDir, pGuideW);
        outBranch = 0u;
    } else if (pSpecBr > 0.0 && uBranch < (pGuideBr + pSpecBr)) {
        w = lumSampleUnbiasedBoundedVNDF(V, n, alpha, uDir);
        if (pGuideBr > 0.0) pGuideW = lumPgEvalQuad8Pdf(pgSlot, pgFace, pgRoot, w);
        outBranch = 1u;
    } else {
        w = sampleCosineHemisphere(n, uDir);
        if (pGuideBr > 0.0) pGuideW = lumPgEvalQuad8Pdf(pgSlot, pgFace, pgRoot, w);
    }
    float nlW = dot(n, w);
    if (nlW <= 0.0) return false;
    float nv = max(dot(n, V), 1e-4);
    float pCosW = nlW * INV_PI;
    float pGgxW = 0.0;
    if (pSpecBr > 0.0) {
        vec3 H = normalize(V + w);
        pGgxW = lumPdfBoundedVNDF(nv, saturate(dot(n, H)), alpha);
    }
    outPCont = pSpecBr * pGgxW + pCosBr * pCosW + pGuideBr * pGuideW;
    outPCos = pCosW;
    if (outPCont <= 1e-12) return false;
    lumEvalPbrBrdfSplit(s, V, n, w, alpha, outFDiff, outFSpec);
    return true;
}

// Pack/unpack guide training record (mirrors live.slang trKey/trPack).
void lumPackGuideTraining(float scale, float lumaL, out uvec2 outPacked) {
    uint pk = packHalf2x16(vec2(min(scale, 65000.0), min(lumaL, 65000.0)));
    outPacked = uvec2(pk, 0u);
}

float lumUnpackGuideScale(uvec2 pk) { return unpackHalf2x16(pk.x).x; }
float lumUnpackGuideLuma(uvec2 pk) { return unpackHalf2x16(pk.x).y; }

#endif


