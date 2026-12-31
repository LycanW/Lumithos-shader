#ifndef LIB_LUMISTRAL_FRAME_UPDATE_GLSL
#define LIB_LUMISTRAL_FRAME_UPDATE_GLSL

#include "/lib/core/Color.glsl"
#include "/lib/sampling/Distributions.glsl"
#include "/lib/frame/Projection.glsl"
#include "/lib/surface/GBuffer.glsl"

#include "/lib/sampling/PathContinuation.glsl"
#include "/lib/cache/CacheWrite.glsl"

const uint  SHARC_TILE_SIZE       = 5u;

// ============================================================================
// Composite deposits radiance into a separate accumulation plane.
// The following prepare4 publishes only slots that received samples.
// ============================================================================


// Primary screen tiles and secondary hits use the same irradiance estimator.
bool lumSharcScreenSeed(uint tileId, ivec2 tileCount, out vec3 x, out vec3 ng) {
    ivec2 tile = ivec2(int(tileId % uint(tileCount.x)), int(tileId / uint(tileCount.x)));
    ivec2 res = ivec2(screenSize());
    uint fIdx = uint(frameCounter);

    uint phase = (fIdx + lumMixBits(tileId)) % (SHARC_TILE_SIZE * SHARC_TILE_SIZE);
    ivec2 sub = ivec2(int(phase % SHARC_TILE_SIZE), int(phase / SHARC_TILE_SIZE));
    ivec2 px = min(tile * int(SHARC_TILE_SIZE) + sub, res - 1);
    float depth = texelFetch(depthtex1, px, 0).r;
    if (depth >= 0.999999) return false;

    vec2 uv = (vec2(px) + 0.5) * texelSize();
    vec3 viewPos = screenToView(vec3(uv, depth));
    x = viewToWorld(viewPos);
    if (!inVoxelBounds(worldToVoxelCell(x))) return false;
    GBufferMat mat = readGBuffer(px);
    if (mat.isHand) return false;
    ng = mat.geoNormal;
    return true;
}

uint lumSharcBudget(ivec2 tileCount) {
    uint tiles = uint(tileCount.x) * uint(tileCount.y);
    return (tiles + LUM_SHARC_UPDATE_STRIDE - 1u) / LUM_SHARC_UPDATE_STRIDE;
}

// One cache step per publication. Later bounces come from the previous
// publication at the hit. Never read this frame's accumulation as history.
vec3 lumSharcStep(vec3 x, vec3 ng, bool secondary, inout uint rng, out vec3 sunPhi) {
    uint face = voxelFaceIndex(ng, true);
    uint lgSlot = 0u, lgCount = 0u;
    float cellIrr = 0.0, cellSunFrac = 0.0;
    bool lgReady = lumLookupCell(x, ng, false, lgSlot, lgCount, cellIrr, cellSunFrac);
    if (!lgReady && secondary) lumRequestCellDirect(x, ng, 0u, x);

    uint pgSlot = 0xffffffffu, pgRoot = 0u;
    float pgAlpha = 0.0;
    vec2 jitterU = vec2(lumRand(rng), lumRand(rng));
    pgSlot = lumPgLookupOrAllocSlot(x, face, jitterU, false);
    if (pgSlot != 0xffffffffu) lumPgReadSlotState(pgSlot, pgRoot, pgAlpha);
    float pGuideBr = (pgRoot > 0u) ? (pgAlpha * 0.75) : 0.0;
    float pCosBr = 1.0 - pGuideBr;

    // Direct irradiance / PI at the cache seed (sun NEE + Plan A local NEE).
    vec3 directPhi = vec3(0.0);
    sunPhi = vec3(0.0);
    float pSun = 0.0, pNee = 0.0;
    vec3 sunDir = getShadowLightDir();
    vec3 sunEnergy = getDirectLightColor();
    bool canSun = (maxOf(sunEnergy) > 1e-5) && (dot(ng, sunDir) > 0.0);
    bool hasLocal = lgReady && (lgCount > 0u);
    if (canSun && hasLocal) {
        float sunVisEst = mix(0.05, 1.0, cellSunFrac);
        float wSun = sunVisEst * luma(sunEnergy) * max(0.05, dot(ng, sunDir)) * 0.25;
        pSun = clamp(wSun / max(wSun + cellIrr, 1e-5), 0.25, 0.75);
        pNee = 1.0 - pSun;
    } else if (canSun) {
        pSun = 1.0;
    } else if (hasLocal) {
        pNee = 1.0;
    }

    float uChoice = lumRand(rng);
    bool solar = pSun > 0.0 && uChoice < pSun;
    vec3 dir = vec3(0.0), incident = vec3(0.0);
    float density = 0.0, denominator = 1.0;
    if (solar) {
        vec2 uSun = vec2(lumRand(rng), lumRand(rng));
        dir = lumSampleSunDisc(sunDir, uSun, 0.0065);
        if (dot(ng, dir) > 0.0) {
            vec3 vis = sampleShadowFastRay(x, ng, vec3(0.0));
            if (maxOf(vis) > 1e-4) {
                incident = sunEnergy * vis;
                density = pSun / LUM_SUN_SOLID_ANGLE;
                denominator = max(pSun, 1e-8);
            }
        }
    } else if (pNee > 0.0 && uChoice - pSun < pNee && hasLocal) {
        LumConnection c;
        if (lumConnectLight(x, ng, lgSlot, lgCount, rng, c)) {
            dir = c.dir;
            incident = c.Le;
            density = lumConnectionPdf(c, pNee);
            denominator = max(density, 1e-20);
        }
    }
    float nl = dot(ng, dir);
    if (density > 0.0 && nl > 0.0) {
        directPhi = lumDiffuseEstimate(incident, dir, nl, density, denominator, pgSlot, face, pgRoot, pGuideBr);
        if (solar) sunPhi = directPhi;
    }

    // Continuation direction: cosine + Plan B guide.
    vec3 w;
    float pGuideW = 0.0;
    vec2 uDir = vec2(lumRand(rng), lumRand(rng));
    if (pGuideBr > 0.0 && lumRand(rng) < pGuideBr) {
        w = lumPgSampleQuad8(pgSlot, face, pgRoot, lumRand(rng), uDir, pGuideW);
    } else {
        w = sampleCosineHemisphere(ng, uDir);
        if (pGuideBr > 0.0) pGuideW = lumPgEvalQuad8Pdf(pgSlot, face, pgRoot, w);
    }

    float nlW = dot(ng, w);
    if (nlW <= 0.0) return directPhi;
    float pCont = pCosBr * (nlW * INV_PI) + pGuideBr * pGuideW;
    if (pCont <= 1e-12) return directPhi;
    float irrWeight = (nlW * INV_PI) / pCont;

    TraceHit next = lumTraceFrom(x, ng, w);
    vec3 mediumTint = next.throughput;
    if (!next.hit) {
        vec3 skyTerm = vec3(0.0);
        if (next.exitedGrid) {
            skyTerm = diffuseSky(w);
            if (maxOf(sunEnergy) > 1e-5 && dot(w, sunDir) >= LUM_SUN_COS_MAX) {
                float pSunSolid = (pSun > 0.0) ? (pSun / LUM_SUN_SOLID_ANGLE) : 0.0;
                float misSkySun = (pSunSolid > 0.0) ? lumMisPowerWeight(pCont, pSunSolid) : 1.0;
                vec3 sunTerm = sunEnergy * (misSkySun / LUM_SUN_SOLID_ANGLE);
                sunPhi += mediumTint * sunTerm * irrWeight;
                skyTerm += sunTerm;
            }
        }
        return directPhi + mediumTint * skyTerm * irrWeight;
    }
    if (next.dist <= 0.0) return directPhi;

    LumSurface ns = lumSurfaceFromHit(next);
    vec3 y = next.worldPos;
    float cosY = dot(ns.geometric, -w);
    if (cosY <= 0.0) return directPhi;

    if (maxOf(ns.emission) > 0.0) {
        float misW = lumReverseMisWeight(lumRayOrigin(x, ng), next, cosY, pCont, true, lgSlot, lgCount, pNee);
        directPhi += mediumTint * ns.emission * (misW * irrWeight);
    }

    uint lod = scSelectLod(y);
    float cs = scCellSize(lod);
    if (next.dist >= cs) {
        vec3 previous;
        if (lumSharcQuery(y, ns.geometric, lod, true, next.dist >= cs * 2.0,
                          rng, false, false, previous)) {
            vec3 link = mediumTint * lumSharcSurfaceAlbedo(ns, cosY) * irrWeight;
            directPhi += link * previous;
        }
    }
    return directPhi;
}

void lumSharcUpdate(uint index, ivec2 tileCount, uint budget) {
    uint fIdx = uint(frameCounter);
    uint tiles = uint(tileCount.x) * uint(tileCount.y);
    uint phase = fIdx % LUM_SHARC_UPDATE_STRIDE;
    uint screenCount = (tiles + LUM_SHARC_UPDATE_STRIDE - 1u - phase) / LUM_SHARC_UPDATE_STRIDE;
    vec3 x, ng;
    uint seed;
    uint hitSlot = SC_TOTAL_SLOTS;
    if (index < screenCount) {
        seed = index * LUM_SHARC_UPDATE_STRIDE + phase;
        if (!lumSharcScreenSeed(seed, tileCount, x, ng)) return;
    } else {
        // Keep the original screen coverage and spend at most one equally
        // sized batch on secondary hits. Under pressure stratify across the
        // entire D1/D2 queue so later passes cannot be permanently starved.
        uint job = index - screenCount;
        if (job >= budget) return;
        uint total = scJobCount();
        if (job >= total) return;
        if (total > budget) {
            float u = float(lumMixBits(fIdx) >> 8u) * (1.0 / 16777216.0);
            job = min(total - 1u, uint((float(job) + u) * (float(total) / float(budget))));
        }
        hitSlot = scLoadJob(job, x, ng);
        seed = hitSlot | 0x80000000u;
    }
    uint rng = lumMixBits(seed ^ 0x51a7c3d1u) ^ lumMixBits(fIdx * 0x9e3779b9u + 17u);

    bool secondary = hitSlot < SC_TOTAL_SLOTS;
    uint lod = scSelectLod(x);
    uint slot = secondary ? hitSlot : lumSharcFindOrAlloc(x, ng, lod);
    if (slot == SC_TOTAL_SLOTS) return;

    // Only the primary level schedules work. Share the result at a seam
    // without queuing a second hit or tracing another path.
    float gap;
    uint neighbor = scNeighborLod(x, lod, gap);
    uint neighborSlot = neighbor == lod ? SC_TOTAL_SLOTS : lumSharcFindOrAlloc(x, ng, neighbor);
    vec3 localSun;
    vec3 phi = lumSharcStep(x, ng, secondary, rng, localSun);
    // Only the seed's direct sunlight is removed for analytic hit lighting.
    lumSharcDeposit(slot, neighborSlot, phi, localSun, rng);
}

#endif
