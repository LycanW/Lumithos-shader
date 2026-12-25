
#define LUMI_OPAQUE_TERRAIN_TRACE

// Pass: Luminolith-style indirect diffuse GI path tracer (Plan A dynamic light
// grid NEE + Plan B online quadtree guiding + SHaRC radiance cache handoff).
// Direct local-light NEE at the primary vertex is evaluated here as well with
// the same grid/guide MIS; deferred1 is kept disabled for this branch.
#define VOXEL_TRACE_REGROUP
#include "/lib/LumistralPath.glsl"
#undef VOXEL_TRACE_REGROUP

layout(local_size_x = 8, local_size_y = 8) in;
#include "/lib/DiffuseReceiver.glsl"

layout(rgba16f) uniform writeonly image2D colorimg3;

// Lumithos' original diffuse bounce count: one traced continuation hit, with
// remaining multi-bounce energy supplied by the radiance cache.
const uint LUM_PATH_MAX_BOUNCES = 1u;

void main() {
    ivec2 bnPx = ivec2(gl_GlobalInvocationID.xy);
    ivec2 px = diffusePixel(bnPx);
    ivec2 res = ivec2(screenSize());
    if (any(greaterThanEqual(px, res))) return;

    vec3 viewPos, worldPos, geoNormal, shadeNormal;
    if (!loadDiffuseReceiver(px, viewPos, worldPos, geoNormal, shadeNormal)) {
        imageStore(colorimg3, px, vec4(0.0));
        return;
    }
    vec2 traceWeights = 1.0 - rasterDiffuseWeights(worldPos);
    if (traceWeights.x <= 0.0) {
        imageStore(colorimg3, px, vec4(0.0, 0.0, 0.0, 64.0));
        return;
    }

    vec3 viewDir = normalize(mat3(gbufferModelViewInverse) * (-viewPos));
    uint fIdx = uint(frameCounter);
    bool isTrain = ((uint(px.x) + 2u * uint(px.y) + fIdx) & 3u) == 0u;
    uint rng = lumMixBits(uint(px.x) + uint(px.y) * 65536u) ^ lumMixBits(fIdx * 0x9e3779b9u + 17u);

    // Deterministic per-pixel guide cell so NEE and continuation MIS agree.
    uint pgFace, pgRoot;
    float pgAlpha;
    uint pgSlot = lumPrimaryGuideSlot(worldPos, geoNormal, px, int(fIdx), isTrain, pgFace, pgRoot, pgAlpha);
    float pGuidePrim = (pgSlot != 0xffffffffu && pgRoot > 0u) ? pgAlpha : 0.0;

    // ---- Plan A primary cell lookup + adaptive local-light NEE ----
    uint slotIdx = 0u, gCount = 0u;
    float cellIrr = 0.0, cellSunFrac = 0.0;
    bool lgReady = lumLookupCell(worldPos, geoNormal, true, slotIdx, gCount, cellIrr, cellSunFrac);
    vec3 sunDir = getShadowLightDir();
    vec3 sunEnergy = getDirectLightColor();
    // Match Luminolith's primarySunLit: actual visible sun, not just facing direction.
    vec3 sunVisPrimary = maxOf(sunEnergy * max(dot(shadeNormal, sunDir), 0.0)) > 1e-5
        ? sampleShadowFastRay(worldPos, shadeNormal, -viewDir) : vec3(0.0);
    bool sunLit = maxOf(sunVisPrimary) > 1e-4;
    float pNeePrim = (lgReady && gCount > 0u)
        ? lumAdaptivePNee(cellIrr, sunLit, shadeNormal, sunDir, sunEnergy) : 0.0;

    vec3 directNee = vec3(0.0);
    float qSolidPrim = 0.0, pNeeOutPrim = 0.0;
    uint emitterPrim = LUM_INVALID_EMITTER;
    if (lgReady && gCount > 0u && pNeePrim > 0.0) {
        vec3 vPosPrimary = worldToVoxelPos(lumRayOrigin(worldPos, geoNormal));
        // Diffuse-only primary continuation mixture (guide + cosine), matching
        // the continuation below; specular primary light stays in deferred2.
        vec3 dN = lumSampleDiffuseNee(worldPos, vPosPrimary, geoNormal, shadeNormal,
                                     slotIdx, gCount, pNeePrim,
                                     pgSlot, pgFace, pgRoot, pGuidePrim,
                                     rng, pNeeOutPrim, qSolidPrim, emitterPrim);
        directNee = dN;
    }
    float prevPNee = pNeePrim;
    uint prevSlot = slotIdx;
    uint prevCount = lgReady ? gCount : 0u;

    // ---- Primary continuation sample (guide / cosine mixture) ----
    float pGuideBr0 = pGuidePrim;
    float pCosBr0 = 1.0 - pGuideBr0;
    LumSurface s0;
    s0.albedo = vec3(0.0); s0.n = shadeNormal; s0.geometric = geoNormal;
    s0.rough = 1.0; s0.metal = 0.0; s0.f0Raw = 0.0; s0.f0 = vec3(0.04);
    s0.ao = 1.0; s0.emission = vec3(0.0);
    vec3 w; float pCont0, pCos0; vec3 fD0, fS0; uint branch0;
    if (!lumSampleContinuation(
            s0, shadeNormal, viewDir, 0.04,
            pgSlot, pgFace, pgRoot, pGuidePrim,
            0.0, pCosBr0, pGuideBr0,
            rng, w, pCont0, fD0, fS0, pCos0, branch0)) {
        vec3 outR = max(directNee, vec3(0.0));
        if (any(isnan(outR)) || any(isinf(outR))) outR = vec3(0.0);
        imageStore(colorimg3, px, vec4(outR, 64.0));
        return;
    }
    if (dot(w, shadeNormal) <= 1e-4 || dot(w, geoNormal) <= 1e-4) {
        vec3 outR = max(directNee, vec3(0.0));
        if (any(isnan(outR)) || any(isinf(outR))) outR = vec3(0.0);
        imageStore(colorimg3, px, vec4(outR, 64.0));
        return;
    }

    // Irradiance/pi throughput at primary: (cos/pi) / pCont.
    vec3 beta = vec3(pCos0 / max(pCont0, 1e-20));
    vec3 L = vec3(0.0);
    float hitDist = 64.0;

    uint trSlot0 = 0xffffffffu, trLeaf0 = 0u;
    uint trSlot1 = 0xffffffffu, trLeaf1 = 0u;
    float trScale0 = 0.0, trY0 = 0.0, trScale1 = 0.0, trY1 = 0.0;
    bool hasTr0 = false, hasTr1 = false;

    // Primary-vertex guide training (beta after primary weight, L prefix = 0).
    if (isTrain && pgSlot != 0xffffffffu && pgRoot > 0u) {
        vec3 T, B, faceN;
        lumFaceBasis(pgFace, T, B, faceN);
        float cosFace = dot(w, faceN);
        float betaLuma = luma(beta);
        if (cosFace > 1e-4 && betaLuma > 1e-4) {
            trSlot0 = pgSlot;
            trLeaf0 = lumPgDirToLeaf(w, pgFace);
            trScale0 = min((cosFace * INV_PI) / max(pCont0 * betaLuma, 1e-6), 65000.0);
            trY0 = 0.0;
            hasTr0 = true;
        }
    }

    // first trace
    TraceHit hit = lumTraceFrom(worldPos, geoNormal, w);
    beta *= hit.throughput;
    if (!hit.hit) {
        if (hit.exitedGrid) L += beta * evalSky(w, false);
    } else {
        hitDist = hit.dist;
        if (hit.dist > 0.0) {
            vec3 x = hit.worldPos;
            LumSurface s = lumSurfaceFromHit(hit);
            vec3 ng = s.geometric;
            vec3 n = s.n;
            vec3 V = -w;
            float accR = 1.0; // primary continuation is cosine/guide diffuse
            prevPNee = pNeePrim;
            prevSlot = slotIdx;
            prevCount = lgReady ? gCount : 0u;
            // Reverse MIS against primary NEE record.
            float cosY = dot(n, -w);
            if (cosY > 0.0) {
                vec3 hitEmit = lumHitEmission(hit);
                if (maxOf(hitEmit) > 0.0) {
                    float misW = lumReverseMisWeight(worldPos, hit, cosY, pCont0,
                                                     prevSlot, prevCount, prevPNee);
                    L += beta * hitEmit * misW;
                }
            }
            bool usedSharc = false;
            float sharcQDist = 0.1;
            float curDist = hit.dist;
            if (LUM_PATH_MAX_BOUNCES <= 1u) {
                float cSizeHit = scCellSize(scSelectLod(x));
                usedSharc = true;
                sharcQDist = (hit.dist >= cSizeHit * 0.5) ? 4.0 : 0.1;
            }

            for (uint depth = 1u; depth < LUM_PATH_MAX_BOUNCES; ++depth) {
                uint lslot = 0u, lcount = 0u;
                float ci = 0.0, csf = 0.0;
                bool lready = lumLookupCell(x, ng, depth >= 1u && depth <= 2u,
                                            lslot, lcount, ci, csf);
                uint gSlot = 0xffffffffu, gFace = lumNormalToFace(ng);
                uint gRoot = 0u;
                float gAlpha = 0.0;
                if (depth <= 1u) {
                    vec2 jitterU = vec2(lumRand(rng), lumRand(rng));
                    gSlot = lumPgLookupOrAllocSlot(x, gFace, jitterU, isTrain);
                    if (gSlot != 0xffffffffu) lumPgReadSlotState(gSlot, gRoot, gAlpha);
                }
                float nv = max(dot(n, V), 1e-4);
                float alpha = max(s.rough * s.rough, 0.004);
                float pSpecBr, pCosBr, pGuideBr;
                lumVertexBranches(s, nv, gRoot, gAlpha, float(depth), pSpecBr, pCosBr, pGuideBr);

                vec3 sunDirL = getShadowLightDir();
                vec3 sunEnergyL = getDirectLightColor();
                bool canSun = (maxOf(sunEnergyL) > 1e-5) && (dot(ng, sunDirL) > 0.0) && (dot(n, sunDirL) > -0.02);
                bool hasLocal = lready && (lcount > 0u);
                float pSun = 0.0, pNee = 0.0;
                if (canSun && hasLocal) {
                    float sunVisEst = mix(0.05, 1.0, csf);
                    float wSun = sunVisEst * luma(sunEnergyL) * max(0.05, dot(n, sunDirL)) * 0.25;
                    pSun = clamp(wSun / max(wSun + ci, 1e-5), 0.25, 0.75);
                    pNee = 1.0 - pSun;
                } else if (canSun) {
                    pSun = 1.0;
                } else if (hasLocal) {
                    pNee = 1.0;
                }

                vec3 vPosL = worldToVoxelPos(lumRayOrigin(x, ng));
                float uChoice = lumRand(rng);
                vec3 neeDiff = vec3(0.0), neeSpec = vec3(0.0);
                if (pSun > 0.0 && uChoice < pSun) {
                    lumEvalSunNee(s, vPosL, ng, n, V, pSun, gSlot, gFace, gRoot, gAlpha,
                                  pSpecBr, pCosBr, pGuideBr, rng, neeDiff, neeSpec);
                } else if (pNee > 0.0 && (uChoice - pSun) < pNee) {
                    bool valid = false;
                    lumEvalLocalNee(s, vPosL, ng, n, V, lslot, lcount, pNee,
                                    gSlot, gFace, gRoot, gAlpha,
                                    pSpecBr, pCosBr, pGuideBr, rng,
                                    neeDiff, neeSpec, valid);
                }
                L += beta * (neeDiff + neeSpec);

                vec3 wNew, fDiffW, fSpecW;
                float pCont = 0.0, pCosW = 0.0; uint branch;
                if (!lumSampleContinuation(s, n, V, alpha, gSlot, gFace, gRoot, gAlpha,
                                           pSpecBr, pCosBr, pGuideBr,
                                           rng, wNew, pCont, fDiffW, fSpecW, pCosW, branch)) break;
                if (dot(wNew, ng) <= 0.0) break;
                vec3 frCos = fDiffW + fSpecW;
                beta *= frCos / max(pCont, 1e-20);
                if (maxOf(beta) <= 1e-7) break;

                // Exact Luminolith accumulated-roughness update for SHaRC handoff.
                float pSpecV = lumSpecBranchProb(s, nv);
                float pDiffShareV = 1.0 - pSpecV;
                float specFloorV = (s.metal >= 0.999) ? 0.40 : 0.15;
                float guideFromDiff = (gRoot > 0u) ? (pDiffShareV * gAlpha) : 0.0;
                float guideFromSpec = (gRoot > 0u && depth <= 1u)
                    ? (max(pSpecV - specFloorV, 0.0) * gAlpha * 0.65 * smoothstep(0.35, 0.70, s.rough)) : 0.0;
                if (branch == 0u) accR = (guideFromDiff >= guideFromSpec) ? 1.0 : min(1.0, accR + s.rough);
                else if (branch == 1u) accR = min(1.0, accR + s.rough);
                else accR = 1.0;

                if (isTrain && depth <= 1u && gSlot != 0xffffffffu) {
                    vec3 T, B, faceN;
                    lumFaceBasis(gFace, T, B, faceN);
                    float cosFace = dot(wNew, faceN);
                    float betaLuma = luma(beta);
                    if (cosFace > 1e-4 && betaLuma > 1e-4) {
                        trSlot1 = gSlot;
                        trLeaf1 = lumPgDirToLeaf(wNew, gFace);
                        trScale1 = min((cosFace * INV_PI) / max(pCont * betaLuma, 1e-6), 65000.0);
                        trY1 = min(luma(L), 65000.0);
                        hasTr1 = true;
                    }
                }

                TraceHit next = lumTraceFrom(x, ng, wNew);
                beta *= next.throughput;
                if (!next.hit) {
                    // Step-limit misses (exitedGrid == false) are not sky escapes;
                    // treating them as open sky injects sun-disc fireflies.
                    if (next.exitedGrid) {
                        L += beta * evalSky(wNew, false);
                        vec3 sun3 = getShadowLightDir();
                        vec3 energy3 = getDirectLightColor();
                        if (maxOf(energy3) > 1e-5 && dot(wNew, sun3) >= LUM_SUN_COS_MAX) {
                            float pSunSolid = (pSun > 0.0) ? (pSun / LUM_SUN_SOLID_ANGLE) : 0.0;
                            float misSkySun = (pSunSolid > 0.0) ? lumMisPowerWeight(pCont, pSunSolid) : 1.0;
                            L += beta * (energy3 * (misSkySun / LUM_SUN_SOLID_ANGLE));
                        }
                    }
                    break;
                }
                if (next.dist <= 0.0) break;

                float cosYNext = dot(next.normal, -wNew);
                if (cosYNext <= 0.0) break;
                vec3 hitEmit = lumHitEmission(next);
                if (maxOf(hitEmit) > 0.0) {
                    float misW = lumReverseMisWeight(x, next, cosYNext, pCont, lslot, lcount, pNee);
                    L += beta * hitEmit * misW;
                }

                // Advance.
                x = next.worldPos;
                s = lumSurfaceFromHit(next);
                ng = s.geometric;
                n = s.n;
                V = -wNew;
                curDist = next.dist;

                float cSize = scCellSize(scSelectLod(x));
                bool coneWide = (accR >= 0.30) && ((s.rough >= 0.25) || (accR >= 0.50));
                bool stopForSharc = (depth == (LUM_PATH_MAX_BOUNCES - 1u)) || (coneWide && next.dist >= cSize);
                if (stopForSharc) {
                    usedSharc = true;
                    sharcQDist = (next.dist >= cSize * 0.5) ? 4.0 : 0.1;
                    break;
                }
            }

            if (usedSharc) {
                vec3 phi;
                if (lumSharcQueryRobust(x, ng, sharcQDist, rng, phi)) {
                    L += beta * lumSharcSurfaceAlbedo(s, max(dot(s.n, V), 1e-4)) * phi;
                }
            }
        }
    }

    // MIS-aware online Plan B training splats (mirror live.slang post-loop).
    float finalLuma = luma(L);
    if (hasTr0) lumPgSplatSample(trSlot0, trLeaf0, max(0.0, finalLuma - trY0) * trScale0);
    if (hasTr1) lumPgSplatSample(trSlot1, trLeaf1, max(0.0, finalLuma - trY1) * trScale1);

    vec3 radiance = max(directNee + L, vec3(0.0)) * (traceWeights.x / traceWeights.y);
    if (any(isnan(radiance)) || any(isinf(radiance))) radiance = vec3(0.0);
    imageStore(colorimg3, px, vec4(radiance, hitDist));
}
