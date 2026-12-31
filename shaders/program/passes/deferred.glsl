#define LUMI_READONLY_REFLECTION_GEOMETRY
#define LUMI_OPAQUE_TERRAIN_TRACE

// D0 selects an emitter at the primary receiver and traces its visibility.
// D1 and D2 reuse the proposal identity for reverse MIS. No cache history is
// overwritten: only this frame's guide tiles are borrowed until reconstruction.
#define LUMI_TRACE_VISIBILITY
#include "/program/IrisBindings.glsl"
#include "/lib/core/Color.glsl"
#include "/lib/surface/ViewDirections.glsl"
#include "/lib/surface/GGX.glsl"
#include "/lib/surface/GBuffer.glsl"
#include "/lib/surface/LabPBR.glsl"
#include "/lib/surface/SpecularResponse.glsl"
#include "/lib/sampling/PathContinuation.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
#include "/lib/lighting/DiffuseReceiver.glsl"
#include "/lib/sampling/PrimarySampling.glsl"

layout(rgba16f) uniform writeonly image2D scratchImg;
layout(rgba32f) uniform writeonly image2D lightGuideImg;
#ifdef LUM_SHARED_CONNECTION
layout(rgba32f) uniform writeonly image2D prevGuideImg;
#endif

void main() {
    ivec2 px = diffusePixel(ivec2(gl_GlobalInvocationID.xy));
    ivec2 res = ivec2(screenSize());
    if (any(greaterThanEqual(px, res))) return;

    vec3 viewPos, worldPos, geoNormal, shadeNormal;
    if (!loadDiffuseReceiver(px, viewPos, worldPos, geoNormal, shadeNormal)) return;

    vec3 viewDir = normalize(mat3(gbufferModelViewInverse) * (-viewPos));
    uint fIdx = uint(frameCounter);
    uint rng = primarySeed(px, fIdx);

    bool isTrain = trainsPrimaryGuide(px, fIdx);
    uint pgFace, pgRoot;
    float pgAlpha;
    uint pgSlot = lumPrimaryGuideSlot(worldPos, geoNormal, px, int(fIdx), isTrain, pgFace, pgRoot, pgAlpha);
    uint initialRng = rng;
    uint slotIdx, gCount;
    float cellIrr, cellSunFrac;
    bool lgReady = lumLookupCell(worldPos, geoNormal, true, slotIdx, gCount, cellIrr, cellSunFrac);
    float pNeePrim = 0.0;
    vec3 directNee = vec3(0.0);
    #ifdef LUM_SHARED_CONNECTION
        PrimaryLight glossy = PrimaryLight(vec3(0.0), 0.0);
    #endif
    if (lgReady && gCount > 0u) {
        pNeePrim = lumPrimaryProbability(worldPos, shadeNormal, viewDir, cellIrr);
        float pGloss = 0.0;
        #ifdef LUM_SHARED_CONNECTION
            float rough, f0;
            bool hand;
            readGBufferSpecMask(px, rough, f0, hand);
            vec3 ns = fixGrazingShadeNormal(shadeNormal, geoNormal, viewDir);
            if (!usesMirrorDirection(rough) && hasSpecularTrace(rough, f0, hand)) {
                pGloss = ns == shadeNormal ? pNeePrim : lumPrimaryProbability(worldPos, ns, viewDir, cellIrr);
                glossy.probability = pGloss;
            }
        #endif
        // Both lobes test the same uniform draw against their own
        // probability. A surviving pair shares the point and segment.
        uint draw = rng;
        float u = lumRand(draw);
        if (pNeePrim > 0.0) rng = draw;
        if (u < max(pNeePrim, pGloss)) {
            LumConnection c;
            if (lumConnectLight(worldPos, geoNormal, slotIdx, gCount, draw, c)) {
                if (u < pNeePrim) {
                    directNee = lumDiffuseConnection(c, pNeePrim, shadeNormal, pgSlot, pgFace, pgRoot, pgAlpha);
                }
                #ifdef LUM_SHARED_CONNECTION
                    if (u < pGloss) {
                        vec3 F0 = evalLabPBRF0(f0, isLabPBRMetal(f0)
                            ? srgbToLinear(unpackUnorm4x8(texelFetch(colortex1, px, 0).r).rgb) : vec3(0.0));
                        vec3 env = evalEnvBRDF(F0, max(dot(ns, viewDir), 1e-4), rough);
                        glossy.radiance = lumGlossyConnection(c, pGloss, ns, viewDir, F0, max(rough * rough, 0.004), env);
                    }
                #endif
            }
            // A glossy-only draw must not advance the diffuse continuation.
            if (u < pNeePrim) rng = draw;
        }
    }
    #ifdef LUM_SHARED_CONNECTION
        imageStore(prevGuideImg, primaryGlossPixel(px, frameCounter),
                   packPrimaryLight(glossy.radiance, glossy.probability));
    #endif
    imageStore(lightGuideImg, px, packPrimaryLight(directNee, pNeePrim));
    imageStore(scratchImg, px, packPrimarySample(slotIdx, gCount, pgSlot, rng - initialRng));
}
