#define LUMI_READONLY_REFLECTION_GEOMETRY
#define LUMI_OPAQUE_TERRAIN_TRACE

// D1 traces the guided diffuse continuation, accounts for emitter hits
// against the D0 proposal, and trains the guide from indirect radiance.
#define LUMI_TRACE_VISIBILITY
#include "/program/IrisBindings.glsl"
#include "/lib/core/Color.glsl"
#include "/lib/lighting/RasterWeights.glsl"
#include "/lib/surface/GBuffer.glsl"
#include "/lib/surface/LabPBR.glsl"
#include "/lib/sampling/PathContinuation.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
#include "/lib/lighting/DiffuseReceiver.glsl"
#include "/lib/sampling/PrimarySampling.glsl"
#include "/lib/history/SurfaceGuide.glsl"

layout(rgba16f) uniform writeonly image2D colorimg3;
layout(rgba16f) uniform readonly image2D scratchImg;
layout(rgba32f) uniform image2D lightGuideImg;

// Lumithos' original diffuse bounce count: one traced continuation hit, with
// remaining multi-bounce energy supplied by the radiance cache.
#define LUM_PATH_MAX_BOUNCES 1

void storeDiffuseSignal(ivec2 px, vec3 value, float hitDistance) {
    vec3 radiance = max(value, vec3(0.0));
    if (any(isnan(radiance)) || any(isinf(radiance))) radiance = vec3(0.0);
    imageStore(colorimg3, px, vec4(radiance, hitDistance));
}

// An 8x8 group covers one of the four training phases of a 16x16 tile.
// The inverse of the training predicate keeps every original sample and seed.
ivec2 continuationPixel() {
    #if defined(SPECULAR_REFLECTIONS) && DEBUG_VIEW == 0 && DIFFUSE_MODE == 2
        uvec2 group = gl_WorkGroupID.xy;
        uvec2 base = group & ~1u;
        if (all(lessThan(base + 1u, gl_NumWorkGroups.xy))) {
            uint lane = gl_LocalInvocationIndex;
            uint phase = (group.x & 1u) + 2u * (group.y & 1u);
            uint y = lane >> 2u;
            uint x = 4u * (lane & 3u) + primaryGuideColumn(y, phase);
            return ivec2(base * 8u + uvec2(x, y));
        }
    #endif
    return diffusePixel(ivec2(gl_GlobalInvocationID.xy));
}

void main() {
    ivec2 px = continuationPixel();
    ivec2 res = ivec2(screenSize());
    if (any(greaterThanEqual(px, res))) return;

    PrimaryLight light = unpackPrimaryLight(imageLoad(lightGuideImg, px));
    #if DIFFUSE_MODE == 2 && DEBUG_VIEW != 1
        // Only this invocation consumes the old direct sample. Once read,
        // replace it with the surface guide for the spatial filter.
        uint normals;
        imageStore(lightGuideImg, px, readCurrentFilterGuide(px, normals));
    #endif

    vec3 viewPos, worldPos, geoNormal, shadeNormal;
    if (!loadDiffuseReceiver(px, viewPos, worldPos, geoNormal, shadeNormal)) {
        imageStore(colorimg3, px, vec4(0.0));
        return;
    }
    vec2 traceWeights = 1.0 - rasterDiffuseWeights(worldPos);
    if (traceWeights.x <= 0.0) {
        storeDiffuseSignal(px, vec3(0.0), 64.0);
        return;
    }

    vec3 viewDir = normalize(mat3(gbufferModelViewInverse) * (-viewPos));
    uint fIdx = uint(frameCounter);
    bool isTrain = trainsPrimaryGuide(px, fIdx);
    #if defined(SPECULAR_REFLECTIONS) && DEBUG_VIEW == 0 && DIFFUSE_MODE == 2
        // A full-rate conductor consumes diffuse irradiance only through the
        // local-hit buffer and neighboring reconstruction. The surface cache
        // already includes local NEE. D13 evaluates the sun separately.
        if (!isTrain && traceWeights.x == 1.0) {
            float rough, f0;
            bool hand;
            readGBufferSpecMask(px, rough, f0, hand);
            if (isLabPBRMetal(f0)) {
                uint seed = sharcPositionSeed(worldPos);
                vec3 indirect;
                if (lumSharcQuery(worldPos, geoNormal, scSelectLod(worldPos),
                                  true, false, seed, false, true, indirect)) {
                    storeDiffuseSignal(px, indirect, 0.0);
                    return;
                }
            }
        }
    #endif
    uint rng = primarySeed(px, fIdx);

    vec3 directNee = light.radiance;
    float pNeePrim = light.probability;
    PrimarySample proposal = unpackPrimarySample(imageLoad(scratchImg, px));
    uint pgFace = voxelFaceIndex(geoNormal, true), pgRoot = 0u;
    float pGuidePrim = 0.0;
    uint pgSlot = proposal.guide;
    if (pgSlot != 0xffffffffu) lumPgReadSlotState(pgSlot, pgRoot, pGuidePrim);
    rng += proposal.draws * LUM_RNG_STEP;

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
            rng, w, pCont0, fD0, fS0, pCos0, branch0) ||
        dot(w, shadeNormal) <= 1e-4 || dot(w, geoNormal) <= 1e-4) {
        storeDiffuseSignal(px, directNee, 64.0);
        return;
    }

    // Irradiance/pi throughput at primary: (cos/pi) / pCont.
    vec3 beta = vec3(pCos0 / max(pCont0, 1e-20));
    vec3 L = vec3(0.0);
    // D13 applies traceWeights.y to this buffer. Only sky and bounces
    // fade earlier. Both MIS estimates of primary emission share y.
    float bounceShare = traceWeights.x / traceWeights.y;
    vec3 primaryLight = directNee;
    float hitDist = 64.0;

    uint trSlot0 = 0xffffffffu, trLeaf0 = 0u;
    float trScale0 = 0.0, trY0 = 0.0;
    bool hasTr0 = false;
    #if LUM_PATH_MAX_BOUNCES > 1
    uint trSlot1 = 0xffffffffu, trLeaf1 = 0u;
    float trScale1 = 0.0, trY1 = 0.0;
    bool hasTr1 = false;
    #endif

    // Primary-vertex guide training (beta after primary weight, L prefix = 0).
    // A new cell learns from the same cosine continuation that seeded the path.
    if (isTrain && pgSlot != 0xffffffffu) {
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
    vec3 lightOrigin = lumRayOrigin(worldPos, geoNormal);
    TraceHit hit = lumTraceFromOrigin(lightOrigin, w);
    beta *= hit.throughput;
    if (!hit.hit) {
        if (hit.exitedGrid) L += beta * diffuseSky(w);
    } else {
        hitDist = hit.dist;
        if (hit.dist > 0.0) {
            vec3 x = hit.worldPos;
            LumSurface s = lumSurfaceFromHit(hit);
            vec3 ng = s.geometric;
            vec3 n = s.n;
            vec3 V = -w;
            // Reverse MIS against primary NEE record.
            float cosY = dot(n, -w);
            if (cosY > 0.0) {
                vec3 hitEmit = s.emission;
                if (maxOf(hitEmit) > 0.0) {
                    float misW = lumReverseMisWeight(lightOrigin, hit, cosY, pCont0, true,
                                                     proposal.slot, proposal.count, pNeePrim);
                    vec3 directHit = beta * hitEmit * misW;
                    // Keep the unmodified continuation in L for path guiding.
                    L += directHit;
                    primaryLight += directHit * (1.0 - bounceShare);
                }
            }
            #if LUM_PATH_MAX_BOUNCES <= 1
            const bool usedSharc = true;
            float sharcQDist = hit.dist >= scCellSize(scSelectLod(x)) * 0.5 ? 4.0 : 0.1;
            #else
            float accR = 1.0; // primary continuation is cosine/guide diffuse
            bool usedSharc = false;
            float sharcQDist = 0.1;
            for (uint depth = 1u; depth < uint(LUM_PATH_MAX_BOUNCES); ++depth) {
                uint lslot = 0u, lcount = 0u;
                float ci = 0.0, csf = 0.0;
                bool lready = lumLookupCell(x, ng, depth >= 1u && depth <= 2u,
                                            lslot, lcount, ci, csf);
                uint gSlot = 0xffffffffu, gFace = voxelFaceIndex(ng, true);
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
                        L += beta * diffuseSky(wNew);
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
                    float misW = lumReverseMisWeight(lumRayOrigin(x, ng), next, cosYNext, pCont, true, lslot, lcount, pNee);
                    L += beta * hitEmit * misW;
                }

                // Advance.
                x = next.worldPos;
                s = lumSurfaceFromHit(next);
                ng = s.geometric;
                n = s.n;
                V = -wNew;

                float cSize = scCellSize(scSelectLod(x));
                bool coneWide = (accR >= 0.30) && ((s.rough >= 0.25) || (accR >= 0.50));
                bool stopForSharc = (depth == (uint(LUM_PATH_MAX_BOUNCES) - 1u)) || (coneWide && next.dist >= cSize);
                if (stopForSharc) {
                    usedSharc = true;
                    sharcQDist = (next.dist >= cSize * 0.5) ? 4.0 : 0.1;
                    break;
                }
            }

            #endif
            if (usedSharc) {
                vec3 phi;
                if (lumSharcQuerySurface(x, ng, sharcQDist, rng, phi)) {
                    L += beta * lumSharcSurfaceAlbedo(s, max(dot(s.n, V), 1e-4)) * phi;
                }
            }
        }
    }

    // MIS-aware online Plan B training splats (mirror live.slang post-loop).
    float finalLuma = luma(L);
    if (hasTr0) lumPgSplatSample(trSlot0, trLeaf0, max(0.0, finalLuma - trY0) * trScale0);
    #if LUM_PATH_MAX_BOUNCES > 1
    if (hasTr1) lumPgSplatSample(trSlot1, trLeaf1, max(0.0, finalLuma - trY1) * trScale1);
    #endif

    storeDiffuseSignal(px, primaryLight + bounceShare * L, hitDist);
}
