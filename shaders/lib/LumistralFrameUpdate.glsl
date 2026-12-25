#ifndef LIB_LUMISTRAL_FRAME_UPDATE_GLSL
#define LIB_LUMISTRAL_FRAME_UPDATE_GLSL

#include "/lib/LumistralPath.glsl"

// ============================================================================
// Luminolith per-frame screen-driven kernels (emitters.slang scanPrimaryGrid,
// cache.slang sharcUpdate) executed from the composite compute pass after the
// current frame G-buffer is available. Build/resolve happen in prepare3/4 of
// the following frame, matching Luminolith's algorithm with a one-frame
// shaderpack scheduling shift.
// ============================================================================


// One 5x5 screen tile (rotating phase) seeds a 4-bounce cosine + Plan B
// guided irradiance random walk, depositing phi into every visited SHaRC cell.
void lumSharcUpdateTile(ivec2 tile, ivec2 tileCount) {
    ivec2 res = ivec2(screenSize());
    uint fIdx = uint(frameCounter);
    uint tileId = uint(tile.x + tile.y * tileCount.x);
    uint rng = lumMixBits(tileId ^ 0x51a7c3d1u) ^ lumMixBits(fIdx * 0x9e3779b9u + 17u);

    uint phase = (fIdx + lumMixBits(tileId)) % (SHARC_TILE_SIZE * SHARC_TILE_SIZE);
    ivec2 sub = ivec2(int(phase % SHARC_TILE_SIZE), int(phase / SHARC_TILE_SIZE));
    ivec2 px = min(tile * int(SHARC_TILE_SIZE) + sub, res - 1);
    float depth = texelFetch(depthtex1, px, 0).r;
    if (depth >= 0.999999) return;

    vec2 uv = (vec2(px) + 0.5) * texelSize();
    vec3 viewPos = screenToView(vec3(uv, depth));
    vec3 worldPos = viewToWorld(viewPos);
    if (!inVoxelBounds(worldToVoxelCell(worldPos))) return;
    GBufferMat mat = readGBuffer(px);
    if (mat.isHand) return;

    LumSurface s = lumSurfaceFromGBuffer(mat);
    vec3 x = worldPos;
    vec3 ng = s.geometric;

    uint vSlots[SHARC_UPDATE_BOUNCES];
    vec3 vDirect[SHARC_UPDATE_BOUNCES];
    vec3 vLink[SHARC_UPDATE_BOUNCES];
    uint vCount = 0u;
    vec3 carryPhi = vec3(0.0);

    const float rayLim = 128.0;

    for (uint k = 0u; k < SHARC_UPDATE_BOUNCES; ++k) {
        uint face = lumNormalToFace(ng);
        uint lod = scSelectLod(x);
        uint slot = lumSharcFindOrAlloc(x, ng, lod);
        if (slot == SC_TOTAL_SLOTS) break;

        uint lgSlot = 0u, lgCount = 0u;
        float cellIrr = 0.0, cellSunFrac = 0.0;
        bool lgReady = lumLookupCell(x, ng, false, lgSlot, lgCount, cellIrr, cellSunFrac);
        if (!lgReady && k >= 1u && k <= 2u) lumRequestCellDirect(x, ng, 0u, x);

        uint pgSlot = 0xffffffffu, pgRoot = 0u;
        float pgAlpha = 0.0;
        if (k <= 1u) {
            vec2 jitterU = vec2(lumRand(rng), lumRand(rng));
            pgSlot = lumPgLookupOrAllocSlot(x, face, jitterU, false);
            if (pgSlot != 0xffffffffu) lumPgReadSlotState(pgSlot, pgRoot, pgAlpha);
        }
        float pGuideBr = (pgRoot > 0u) ? (pgAlpha * 0.75) : 0.0;
        float pCosBr = 1.0 - pGuideBr;

        // Direct irradiance / PI at vertex k (sun NEE + Plan A local NEE).
        vec3 directPhi = vec3(0.0);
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

        vec3 vPos = worldToVoxelPos(lumRayOrigin(x, ng));
        float uChoice = lumRand(rng);
        if (pSun > 0.0 && uChoice < pSun) {
            vec2 uSun = vec2(lumRand(rng), lumRand(rng));
            vec3 sDir = lumSampleSunDisc(sunDir, uSun, 0.0065);
            if (dot(ng, sDir) > 0.0) {
                vec3 shVis = sampleShadowFastRay(x, ng, vec3(0.0));
                if (maxOf(shVis) > 1e-4) {
                    float nlS = max(dot(ng, sDir), 0.0);
                    float pCosS = nlS * INV_PI;
                    float pGuideS = (pGuideBr > 0.0) ? lumPgEvalQuad8Pdf(pgSlot, face, pgRoot, sDir) : 0.0;
                    float pContS = pCosBr * pCosS + pGuideBr * pGuideS;
                    float misSun = lumMisPowerWeight(pSun / LUM_SUN_SOLID_ANGLE, pContS);
                    directPhi += sunEnergy * shVis * ((nlS * INV_PI) * (misSun / max(pSun, 1e-8)));
                }
            }
        } else if (pNee > 0.0 && (uChoice - pSun) < pNee && hasLocal) {
            uint raw; float pmf;
            if (lumSampleO1(lgSlot, lgCount, lumRand(rng), raw, pmf)) {
                vec3 emitRgb, lDir; float r2, cosY, invAreaPdf;
                vec2 uSurf = vec2(lumRand(rng), lumRand(rng));
                if (lumSampleEmitterPoint(raw, vPos, ng, uSurf, emitRgb, lDir, r2, cosY, invAreaPdf)) {
                    float nl = dot(ng, lDir);
                    if (nl > 0.0) {
                        float qArea = (pNee * pmf) / max(invAreaPdf, 1e-20);
                        float qSolid = qArea * (r2 / max(cosY, 1e-6));
                        float pCosNee = nl * INV_PI;
                        float pGuideNee = (pGuideBr > 0.0) ? lumPgEvalQuad8Pdf(pgSlot, face, pgRoot, lDir) : 0.0;
                        float pContNee = pCosBr * pCosNee + pGuideBr * pGuideNee;
                        float misW = lumMisPowerWeight(qSolid, pContNee);
                        directPhi += emitRgb * ((nl * INV_PI) * (misW / max(qSolid, 1e-20)));
                    }
                }
            }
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
        if (nlW <= 0.0) {
            vSlots[vCount] = slot;
            vDirect[vCount] = directPhi;
            vLink[vCount] = vec3(0.0);
            vCount++;
            break;
        }
        float pCont = pCosBr * (nlW * INV_PI) + pGuideBr * pGuideW;
        if (pCont <= 1e-12) {
            vSlots[vCount] = slot;
            vDirect[vCount] = directPhi;
            vLink[vCount] = vec3(0.0);
            vCount++;
            break;
        }
        float irrWeight = (nlW * INV_PI) / pCont;

        TraceHit next = lumTraceFrom(x, ng, w);
        vec3 mediumTint = next.hit ? next.throughput : vec3(1.0);
        if (!next.hit) {
            vec3 skyTerm = vec3(0.0);
            if (next.exitedGrid) {
                skyTerm = evalSky(w, false);
                if (maxOf(sunEnergy) > 1e-5 && dot(w, sunDir) >= LUM_SUN_COS_MAX) {
                    float pSunSolid = (pSun > 0.0) ? (pSun / LUM_SUN_SOLID_ANGLE) : 0.0;
                    float misSkySun = (pSunSolid > 0.0) ? lumMisPowerWeight(pCont, pSunSolid) : 1.0;
                    skyTerm += sunEnergy * (misSkySun / LUM_SUN_SOLID_ANGLE);
                }
            }
            vSlots[vCount] = slot;
            vDirect[vCount] = directPhi + mediumTint * skyTerm * irrWeight;
            vLink[vCount] = vec3(0.0);
            vCount++;
            break;
        }
        if (next.dist <= 0.0) {
            vSlots[vCount] = slot;
            vDirect[vCount] = directPhi;
            vLink[vCount] = vec3(0.0);
            vCount++;
            break;
        }

        LumSurface ns = lumSurfaceFromHit(next);
        vec3 y = next.worldPos;
        float cosY = dot(ns.geometric, -w);
        if (cosY <= 0.0) {
            vSlots[vCount] = slot;
            vDirect[vCount] = directPhi;
            vLink[vCount] = vec3(0.0);
            vCount++;
            break;
        }

        if (maxOf(ns.emission) > 0.0) {
            float misW = lumReverseMisWeight(x, next, cosY, pCont, lgSlot, lgCount, pNee);
            directPhi += mediumTint * ns.emission * (misW * irrWeight);
        }

        vec3 reflLink = mediumTint * lumSharcSurfaceAlbedo(ns, cosY) * irrWeight;
        vSlots[vCount] = slot;
        vDirect[vCount] = directPhi;
        vLink[vCount] = reflLink;
        vCount++;

        if (k == (SHARC_UPDATE_BOUNCES - 1u)) {
            float csEnd = scCellSize(scSelectLod(y));
            if (next.dist >= csEnd) {
                vec3 prevPhi;
                if (lumSharcQueryRobust(y, ns.geometric, next.dist, rng, prevPhi)) carryPhi = prevPhi;
            }
            break;
        }

        x = y;
        ng = ns.geometric;
        s = ns;
    }

    for (int i = int(vCount) - 1; i >= 0; --i) {
        carryPhi = vDirect[i] + vLink[i] * carryPhi;
        if (vSlots[i] < SC_TOTAL_SLOTS) lumSharcDeposit(vSlots[i], carryPhi, rng);
    }
}

#endif

