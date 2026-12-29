#ifndef LIB_EMITTER_SAMPLING_GLSL
#define LIB_EMITTER_SAMPLING_GLSL

#define TRACE_LOCAL_LIGHTS
#include "/lib/Raytrace.glsl"
#undef TRACE_LOCAL_LIGHTS
#include "/lib/EmitterContribution.glsl"
#include "/lib/EmitterTextureSampling.glsl"

struct EmitterSample {
    vec3 position;
    vec3 normal;
    vec2 uv;
    vec3 tint;
    float blockEmission;
    float inverseAreaPdf;
    bool translucent;
    bool triangle;
};

// Match traced hits at LOD 1. The importance distribution still uses level-zero emission.
bool evaluateEmitterMaterial(EmitterSample point, ivec2 specSize, out vec3 albedo, out float emission) {
    vec4 tex = textureLod(colortex14, point.uv, 1.0);
    if (tex.a < 0.1) return false;
    albedo = srgbToLinear(tex.rgb * point.tint);
    float coverage = point.translucent ? tex.a : 1.0;
    bool authored;
    emission = lightTexelEmission(point.uv, specSize, point.blockEmission * coverage, albedo, authored);
    return !(emission <= 0.0 || maxOf(albedo) <= 0.0);
}

EmitterSample sampleEmitterSurface(uint rawIdx, ivec3 voxel, vec3 receiver, vec2 random) {
    EmitterSample samplePoint;
    samplePoint.inverseAreaPdf = 0.0;
    uvec4 shape = lightList.shapes[rawIdx];
    uint countPart = shape.x & 0x00FFFFFFu;
    if (countPart == 0u) return samplePoint;
    vec3 voxelOrigin = vec3(voxel);
    samplePoint.triangle = (shape.x & EMITTER_CUBE) == 0u;

    if (samplePoint.triangle) {
        uint start = shape.y;
        float totalFlux = uintBitsToFloat(shape.z);
        if (totalFlux <= 0.0) return samplePoint;
        float draw = clamp(random.x, 0.0, 0.99999994) * totalFlux;
        uint lo = 0u;
        uint hi = countPart - 1u;
        while (lo < hi) {
            uint mid = (lo + hi) >> 1u;
            float upper = uintBitsToFloat(EMITTER_TRI(start + mid).y);
            if (draw < upper) hi = mid;
            else lo = mid + 1u;
        }

        float lower = (lo == 0u) ? 0.0 : uintBitsToFloat(EMITTER_TRI(start + lo - 1u).y);
        uvec2 entry = EMITTER_TRI(start + lo);
        float triFlux = max(uintBitsToFloat(entry.y) - lower, 0.0);
        if (triFlux <= 0.0) return samplePoint;

        vec3 p0, e1, e2;
        vec2 uv0, uv1, uv2;
        uint nextIndex;
        ScenePrim prim = readScenePrimitive(entry.x);
        unpackScenePrim(prim, p0, e1, e2, uv0, uv1, uv2, samplePoint.tint,
                        samplePoint.blockEmission, samplePoint.translucent, nextIndex);
        bool isQuad = isSceneQuad(prim.traversal.x);
        vec3 crossN = cross(e1, e2);
        float crossLen = length(crossN);
        float area = emitterPrimitiveArea(crossLen, isQuad);
        float inversePdf = emitterPrimitiveInversePdf(area, totalFlux, triFlux);
        if (inversePdf <= 0.0) return samplePoint;
        // Reuse residual inside the selected flux CDF interval as uniform draw.
        float u0 = clamp((draw - lower) / triFlux, 0.0, 1.0);
        vec3 local;
        vec2 sUV;
        if (isQuad) {
            local = p0 + e1 * u0 + (e2 - e1) * random.y;
            sUV = uv0 + (uv1 - uv0) * u0 + (uv2 - uv1) * random.y;
        } else {
            float root = sqrt(u0);
            float u = root * random.y;
            float v = root - u;
            local = p0 + e1 * u + e2 * v;
            sUV = uv0 * (1.0 - root) + uv1 * u + uv2 * v;
        }
        vec3 normal = crossN / crossLen;
        if (!inEmitterCell(local, normal)) return samplePoint;

        samplePoint.position = voxelOrigin + local;
        samplePoint.normal = normal;
        samplePoint.uv = sUV;
        samplePoint.inverseAreaPdf = inversePdf;
    } else {
        uint faces = frontEmitterFaces(shape.x & 63u, receiver - voxelOrigin);
        if (faces == 0u) return samplePoint;
        // Weight front-facing faces by quantized per-face flux stored in shape.z (6x5 bits).
        uint packedW = shape.z;
        float totalW = 0.0;
        uint m = faces;
        while (m != 0u) {
            uint f = uint(findLSB(m));
            m &= m - 1u;
            totalW += float(max((packedW >> (5u * f)) & 31u, 1u));
        }
        float drawW = clamp(random.x, 0.0, 0.99999994) * totalW;
        uint face = 0u;
        float faceW = 1.0;
        m = faces;
        while (m != 0u) {
            uint f = uint(findLSB(m));
            m &= m - 1u;
            float w = float(max((packedW >> (5u * f)) & 31u, 1u));
            if (drawW < w || m == 0u) {
                face = f;
                faceW = w;
                break;
            }
            drawW -= w;
        }
        float invFacePickPdf = totalW / faceW;
        vec3 normal = faceIndexToNormal(face);
        vec3 tangent, bitangent;
        faceBasis(face, tangent, bitangent);
        float inverseTexPdf = 1.0;
        vec2 faceST = vec2(clamp(drawW / faceW, 0.0, 0.99999994), random.y);
        uint slot = voxelLinearIndex(voxel);
        uint desc = readSurfaceFace(slot, face);
        if ((shape.x & EMITTER_MATERIAL_BIT) != 0u) {
            faceST = sampleMaterialFace(desc, faceST, inverseTexPdf);
        }
        float u = faceST.x;
        float v = faceST.y;
        vec3 local = 0.5 + normal * 0.5 + tangent * (u - 0.5) + bitangent * (v - 0.5);

        vec2 invAtlas = 1.0 / vec2(sceneAtlasSize());
        bool tinted;
        samplePoint.uv = decodeFaceAtlasUV(desc, face, local, invAtlas, tinted,
                                           samplePoint.translucent, samplePoint.blockEmission);
        samplePoint.position = voxelOrigin + local;
        samplePoint.normal = normal;
        samplePoint.tint = unpackFaceTint(surfacePool.surfaces[slot].tintAndSky, tinted);
        samplePoint.inverseAreaPdf = invFacePickPdf * inverseTexPdf;
    }
    return samplePoint;
}

// Evaluate one chosen emitter (compactIdx) with an already known sampling PDF (inverseLightPdf).
// Returns unbiased direct radiance (before clamping); outRawLuma carries unoccluded-feedback magnitude.
vec3 evaluateChosenEmitter(uint rawIdx, ivec3 voxel, vec3 vPos, vec3 normal, float inverseLightPdf,
                           vec2 surfaceRandom, out vec3 outLightDir, out bool outMaterial, out float outContribLuma) {
    outLightDir = vec3(0.0, 1.0, 0.0);
    outMaterial = false;
    outContribLuma = 0.0;
    vec4 lamp = lightList.lights[rawIdx].posAndPower;
    vec3 deltaCenter = lamp.xyz - vPos;
    float share = localLightWindow(dot(deltaCenter, deltaCenter), lamp.w);
    if (share <= 0.0) return vec3(0.0);

    uvec4 shape = lightList.shapes[rawIdx];
    outMaterial = (shape.x & EMITTER_MATERIAL_BIT) != 0u;
    EmitterSample point = sampleEmitterSurface(rawIdx, voxel, vPos, surfaceRandom);
    if (point.inverseAreaPdf <= 0.0) return vec3(0.0);

    vec3 delta = point.position - vPos;
    float dist2 = dot(delta, delta);
    if (dist2 <= 1e-8) return vec3(0.0);
    float distanceToLight = sqrt(dist2);
    vec3 direction = delta / distanceToLight;
    float NoL = dot(normal, direction);
    float projected = dot(point.normal, -direction);
    float emitterCosine = point.triangle ? abs(projected) : projected;
    if (min(NoL, emitterCosine) <= 0.0) return vec3(0.0);

    vec3 albedo;
    float emission;
    if (!evaluateEmitterMaterial(point, textureSize(colortex15, 0), albedo, emission)) return vec3(0.0);

    vec3 visibility = traceVisibility(vPos, direction, distanceToLight);
    if (maxOf(visibility) <= 1e-4) return vec3(0.0);
    outLightDir = direction;

    float geometry = NoL * emitterCosine * INV_PI / dist2;
    vec3 unscaled = albedo * visibility * (emission * EMISSIVE_SCALE * geometry * point.inverseAreaPdf * share);
    outContribLuma = luma(unscaled);
    return unscaled * inverseLightPdf;
}

// PCG RXS-M-XS. Keep discrete choices independent of the blue-noise texel rank.
uint emitterRandomBits(uint seed) {
    uint state = seed * 747796405u + 2891336453u;
    uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return (word >> 22u) ^ word;
}

// Resolve up to four stratified draws in one scan. Keep Z/Y/X order and
// subtract each weight separately, just as in the single-draw selection.
void chooseEmitterCells(ivec3 cMin, ivec3 cMax, uint columns, vec3 vPos, vec4 draws,
                        out uvec4 ids, out vec4 weights) {
    ids = uvec4(EMITTER_INVALID_INDEX);
    weights = vec4(0.0);
    for (int z = cMin.z; z <= cMax.z; ++z) {
        for (int y = cMin.y; y <= cMax.y; ++y) {
            uint bits = emitterRow(y, z, columns);
            while (bits != 0u) {
                ivec3 cell = ivec3(findLSB(bits), y, z);
                bits &= bits - 1u;
                uint id = emitterCellId(cell);
                float cw = emitterCellWeight(id, cell, vPos, vPos);
                if (cw <= 0.0) continue;
                bvec4 take = lessThan(draws, vec4(cw));
                ids = uvec4(take.x ? id : ids.x, take.y ? id : ids.y,
                            take.z ? id : ids.z, take.w ? id : ids.w);
                weights = mix(weights, vec4(cw), take);
                // Far above the sum of MAX_SCENE_LIGHTS clamped fluxes.
                draws = mix(draws - cw, vec4(1e30), take);
            }
        }
    }
}

// Flux-weighted spatial-cell RIS used by world-space consumers (prepare3 RC update).
vec3 sampleDirectLightsNEE(vec3 worldPos, vec3 normal, int maxCandidates, uint seed, float cellRandom, vec2 surfaceRandom,
                           out vec3 outLightDir, out bool selectedMaterial) {
    outLightDir = vec3(0.0, 1.0, 0.0);
    selectedMaterial = false;
    if (!hasActiveEmitters()) return vec3(0.0);

    vec3 vPos = worldToVoxelPos(worldPos);
    if (!inVoxelBounds(ivec3(floor(vPos)))) return vec3(0.0);
    ivec3 cMin, cMax;
    emitterCellBounds(vPos, vPos, cMin, cMax);

    uint columns = emitterColumns(cMin.x, cMax.x);
    float totalCellW = 0.0;
    for (int z = cMin.z; z <= cMax.z; ++z) {
        for (int y = cMin.y; y <= cMax.y; ++y) {
            uint bits = emitterRow(y, z, columns);
            while (bits != 0u) {
                ivec3 cell = ivec3(findLSB(bits), y, z);
                bits &= bits - 1u;
                totalCellW += emitterCellWeight(emitterCellId(cell), cell, vPos, vPos);
            }
        }
    }
    if (totalCellW <= 0.0) return vec3(0.0);

    int nCand = max(min(maxCandidates, 8), 1);
    float wSum = 0.0;
    float selTarget = 0.0;
    uint selectedRaw = EMITTER_INVALID_INDEX;
    // The reservoir draw must be independent of the entire candidate sequence.
    float pick = float(emitterRandomBits(seed) >> 8u) * (1.0 / 16777216.0);
    float lightOffset = float(emitterRandomBits(seed ^ 0x68bc21ebu) >> 8u) * (1.0 / 16777216.0);
    float extent = emitterHorizonExtent(normal);

    uvec4 cells;
    vec4 weights;
    for (int i = 0; i < nCand; ++i) {
        if ((i & 3) == 0) {
            vec4 strata = float(i) + vec4(0.0, 1.0, 2.0, 3.0);
            vec4 draws = fract(cellRandom + strata / float(nCand)) * totalCellW;
            chooseEmitterCells(cMin, cMax, columns, vPos, draws, cells, weights);
        }
        uint chosenCell = cells[i & 3];
        if (chosenCell == EMITTER_INVALID_INDEX) continue;
        float chosenCW = weights[i & 3];
        float uL = fract(lightOffset + float(i) * 0.569840296);
        float lightProb;
        uint compactIdx = sampleLightInCell(chosenCell, uL, lightProb);
        if (compactIdx == EMITTER_INVALID_INDEX || lightProb <= 0.0) continue;
        float qPdf = (chosenCW / totalCellW) * lightProb;

        float flux, reach;
        vec4 compact = unpackCompactLight(lightList.compactLights[compactIdx], flux, reach);
        vec3 delta = compact.xyz - vPos;
        float dist2 = dot(delta, delta);
        float share = localLightWindow(dist2, reach);
        if (share <= 0.0 || flux <= 0.0) continue;
        vec3 center = floor(compact.xyz) + 0.5 - vPos;
        float projected = dot(center, normal);
        if (projected + extent <= 0.0) continue;
        float cosine = saturate(max(dot(delta, normal), 0.25 * (projected + extent)) * inversesqrt(max(dist2, 1e-4)));
        float targetW = flux * share * cosine / (dist2 + 0.35);
        float risW = targetW / max(qPdf, 1e-8);
        if (risW <= 0.0) continue;

        float nextSum = wSum + risW;
        float draw = pick * nextSum;
        if (draw < risW) {
            selectedRaw = lightList.compactRawIdx[compactIdx];
            selTarget = targetW;
            pick = draw / risW;
        } else {
            pick = (draw - risW) / wSum;
        }
        pick = min(pick, 0.99999994);
        wSum = nextSum;
    }
    if (selectedRaw == EMITTER_INVALID_INDEX || selTarget <= 0.0) return vec3(0.0);

    float invRisPdf = wSum / (float(nCand) * selTarget);
    ivec3 voxel = ivec3(floor(lightList.lights[selectedRaw].posAndPower.xyz));
    float contribLuma;
    return evaluateChosenEmitter(selectedRaw, voxel, vPos, normal, invRisPdf, surfaceRandom,
                                 outLightDir, selectedMaterial, contribLuma);
}

#endif
