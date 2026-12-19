// Resolve unified emission (Track 1 cubes + Track 2 non-cubes, including pure LabPBR material emitters)
// for the voxel candidates registered during scene capture.
#include "/lib/EmitterGeometry.glsl"
#include "/lib/EmitterAtlas.glsl"

layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(64, 1, 1); // 64 * 64 = 4,096 = MAX_SCENE_LIGHTS

#include "/lib/EmitterBuild.glsl"

uint packFaceWeights(float faceFlux[6], uint emittingFaces) {
    float maxW = 0.0;
    for (uint f = 0u; f < 6u; ++f) {
        if ((emittingFaces & (1u << f)) != 0u) maxW = max(maxW, faceFlux[f]);
    }
    if (maxW <= 0.0) return 0u;
    uint packedWeights = 0u;
    for (uint f = 0u; f < 6u; ++f) {
        if ((emittingFaces & (1u << f)) == 0u) continue;
        uint q = uint(clamp(round(31.0 * faceFlux[f] / maxW), 1.0, 31.0));
        packedWeights |= q << (5u * f);
    }
    return packedWeights;
}

void main() {
    uint idx = gl_GlobalInvocationID.x;
    uint lCount = emitterCandidateCount();
    if (idx >= lCount) return;

    lightList.pending[idx] = 0u;
    lightList.lightToCompact[idx] = EMITTER_INVALID_INDEX;
    lightList.shapes[idx] = uvec4(0u);
    vec4 pAndP = lightList.lights[idx].posAndPower;
    ivec3 v = ivec3(floor(pAndP.xyz));
    if (!inVoxelBounds(v)) {
        writeEmitterLight(idx, pAndP.xyz, 0.0, vec3(0.0), 0.0);
        return;
    }

    uint slot = voxelLinearIndex(v);
    SurfaceVoxel sv = readSurface(slot);
    ivec2 atlasTexSize = sceneAtlasSize();
    vec2  invAtlasSize = 1.0 / vec2(atlasTexSize);
    ivec2 specSize = textureSize(colortex15, 0);

    // 1) Track 1 full-cube emitters: integrate all 6 faces (both vanilla block emission and pure LabPBR emission).
    float faceFlux[6];
    for (uint f = 0u; f < 6u; ++f) faceFlux[f] = 0.0;
    uint emittingFaces = 0u;
    bool hasVanillaFace = false;
    bool hasMaterialFace = false;
    float bestBlockEmit = 0.0;
    vec3 totalRgb = vec3(0.0);
    float totalFlux = 0.0;
    float unitEmitSum = 0.0;
    float unitEmitCount = 0.0;
    vec3 vanillaColorSum = vec3(0.0);
    float vanillaColorW = 0.0;

    for (uint f = 0u; f < 6u; ++f) {
        uint d = sv.face[f];
        if (d == 0u) continue;
        uint e4 = faceEmissionLevel(d);
        if (e4 > 0u) {
            // 2x2 stratified sample per face captures partial emissive sprites better than 1 center tap.
            vec3 faceSum = vec3(0.0);
            float faceEmitSum = 0.0;
            bool isTinted = false;
            bool isTrans = false;
            float blockEmit = 0.0;
            vec3 tintSrgb = vec3(1.0);
            vec3 faceNormal = faceIndexToNormal(f);
            vec3 T, B;
            faceBasis(f, T, B);
            for (int sy = 0; sy < 2; ++sy) {
                for (int sx = 0; sx < 2; ++sx) {
                    vec3 local = 0.5 + 0.5 * faceNormal
                               + T * ((float(sx) + 0.5) * 0.5 - 0.5)
                               + B * ((float(sy) + 0.5) * 0.5 - 0.5);
                    vec2 uv = decodeFaceAtlasUV(d, f, local, invAtlasSize, isTinted, isTrans, blockEmit);
                    tintSrgb = unpackFaceTint(sv.tintAndSky, isTinted);
                    vec4 tex = textureLod(colortex14, uv, 1.0);
                    if (tex.a < 0.1) continue;
                    vec3 albLin = srgbToLinear(tex.rgb * tintSrgb);
                    bool authored;
                    float e = lightTexelEmission(uv, specSize, blockEmit * (isTrans ? tex.a : 1.0), albLin, authored);
                    faceSum += albLin * e;
                    faceEmitSum += e;
                }
            }
            vec3 faceRgb = faceSum * 0.25;
            float ff = luma(faceRgb);
            if (ff > 1e-5) {
                emittingFaces |= 1u << f;
                faceFlux[f] = ff;
                totalRgb += faceRgb;
                totalFlux += ff;
                unitEmitSum += faceEmitSum * 0.25;
                unitEmitCount += 1.0;
                vanillaColorSum += faceRgb;
                vanillaColorW += ff;
                hasVanillaFace = true;
                bestBlockEmit = max(bestBlockEmit, blockEmit);
            }
        } else {
            vec4 moment = cubeEmitterMoment(d, atlasTexSize);
            if (maxOf(moment.rgb) <= 0.0) continue;
            if (faceIsTinted(d)) moment.rgb *= srgbToLinear(unpackTint(sv.tintAndSky));
            float ff = luma(moment.rgb);
            if (ff > 1e-5) {
                emittingFaces |= 1u << f;
                faceFlux[f] = ff;
                totalRgb += moment.rgb;
                totalFlux += ff;
                unitEmitSum += maxOf(moment.rgb) / max(moment.a, 1e-4);
                unitEmitCount += 1.0;
                hasMaterialFace = true;
            }
        }
    }

    if (emittingFaces != 0u && totalFlux > 1e-5) {
        float avgUnitEmit = unitEmitSum / max(unitEmitCount, 1.0);
        float reach = hasVanillaFace
            ? clamp(bestBlockEmit * LOCAL_LIGHT_MAX_REACH, 4.0, LOCAL_LIGHT_MAX_REACH)
            : clamp(sqrt(max(maxOf(totalRgb) * 2.0, 0.0)) * LOCAL_LIGHT_MAX_REACH, 4.0, LOCAL_LIGHT_MAX_REACH);
        vec3 color = (hasVanillaFace && vanillaColorW > 0.0)
            ? (vanillaColorSum / max(unitEmitSum, 1e-4))
            : (totalRgb / max(avgUnitEmit, 1e-4));
        // Store totalRgb directly when pure material so prepare5 can evaluate exact flux without re-sampling.
        vec3 storeColor = hasVanillaFace ? color : totalRgb;
        uint flags = EMITTER_CUBE | emittingFaces | ((hasMaterialFace && !hasVanillaFace) ? EMITTER_MATERIAL_BIT : 0u);
        uint packedWeights = packFaceWeights(faceFlux, emittingFaces);
        writeEmitterLight(idx, vec3(v) + 0.5, reach, storeColor, totalFlux);
        lightList.shapes[idx] = uvec4(flags, floatBitsToUint(totalFlux), packedWeights, floatBitsToUint(avgUnitEmit));
        if (hasMaterialFace && !hasVanillaFace) atomicOr(lightList.hasMaterialLight, 1u);
        binLight(v, sv.primHead, idx, reach, totalFlux);
        return;
    }

    // 2) Track 2 non-cube emitters: include BOTH vanilla (e4 > 0) and pure LabPBR material-emissive triangles.
    // Integrate flux per triangle and exclude non-emitting parts (such as dark torch sticks) from emitterTris[].
    uint primIdx = sv.primHead;
    vec3 sumCol = vec3(0.0);
    vec3 sumPos = vec3(0.0);
    vec3 totalTriRgb = vec3(0.0);
    float totalTriFlux = 0.0;
    float totalArea = 0.0;
    float bestTriBlockEmit = 0.0;
    bool hasVanillaTri = false;
    bool hasMaterialTri = false;

    const int MAX_LOCAL_TRIS = 64;
    uint localPrims[MAX_LOCAL_TRIS];
    float localFlux[MAX_LOCAL_TRIS];
    uint localCount = 0u;

    const vec2 baryUV[6] = vec2[6](
        vec2(0.333333, 0.333333),
        vec2(0.60, 0.20),
        vec2(0.20, 0.60),
        vec2(0.20, 0.20),
        vec2(0.76, 0.12),
        vec2(0.12, 0.76)
    );

    for (int guard = 0; guard < EMITTER_TRIANGLE_LIMIT && primIdx != PRIM_END; ++guard) {
        ScenePrim pr = readScenePrimitive(primIdx);
        uint nextIdx = pr.traversal.y;
        uint materialFlags = pr.material.w;
        if (!scenePrimWater(materialFlags)) {
            uint e4 = scenePrimEmissionLevel(materialFlags);
            vec3 p0, e1, e2, tintSrgb;
            vec2 uv0, uv1, uv2;
            float primEmit;
            bool primTrans;
            uint dummyNext;
            unpackScenePrim(pr, p0, e1, e2, uv0, uv1, uv2, tintSrgb, primEmit, primTrans, dummyNext);
            bool isQuad = isSceneQuad(pr.traversal.x);
            bool maybeEmit = (e4 > 0u) || triAtlasMayEmit(uv0, uv1, uv2, atlasTexSize)
                          || (isQuad && triAtlasMayEmit(uv0, uv2, uv0 + uv2 - uv1, atlasTexSize));
            if (maybeEmit) {
                float area = (isQuad ? 1.0 : 0.5) * length(cross(e1, e2));
                if (area > 1e-6) {
                    vec3 triRgbSum = vec3(0.0);
                    vec3 triPosSum = vec3(0.0);
                    float triWSum = 0.0;
                    bool triAuthored = false;
                    for (int s = 0; s < 6; ++s) {
                        vec2 sUV;
                        vec3 localPt;
                        if (isQuad) {
                            float qa = (float(s % 3) + 0.5) * (1.0 / 3.0);
                            float qb = (float(s / 3) + 0.5) * 0.5;
                            sUV = uv0 + (uv1 - uv0) * qa + (uv2 - uv1) * qb;
                            localPt = p0 + e1 * qa + (e2 - e1) * qb;
                        } else {
                            vec2 buv = baryUV[s];
                            float b0 = 1.0 - buv.x - buv.y;
                            sUV = uv0 * b0 + uv1 * buv.x + uv2 * buv.y;
                            localPt = p0 + e1 * buv.x + e2 * buv.y;
                        }
                        vec4 tex = textureLod(colortex14, sUV, 0.0);
                        if (tex.a < 0.1) continue;
                        vec3 albLin = srgbToLinear(tex.rgb * tintSrgb);
                        bool authored;
                        float emitStr = lightTexelEmission(sUV, specSize, primEmit * (primTrans ? tex.a : 1.0), albLin, authored);
                        if (emitStr <= 0.0) continue;
                        vec3 eRgb = albLin * emitStr;
                        float w = luma(eRgb);
                        triRgbSum += eRgb;
                        triPosSum += (vec3(v) + clamp(localPt, vec3(0.02), vec3(0.98))) * w;
                        triWSum += w;
                        if (authored) triAuthored = true;
                    }
                    vec3 triRgb = (triRgbSum * (1.0 / 6.0)) * area;
                    float triFlux = luma(triRgb);
                    if (triFlux > 1e-6 && localCount < uint(MAX_LOCAL_TRIS)) {
                        localPrims[localCount] = primIdx;
                        localFlux[localCount] = triFlux;
                        localCount++;
                        totalTriRgb += triRgb;
                        totalTriFlux += triFlux;
                        totalArea += area;
                        sumCol += triRgb;
                        if (triWSum > 0.0) sumPos += (triPosSum / triWSum) * triFlux;
                        if (e4 > 0u) {
                            hasVanillaTri = true;
                            bestTriBlockEmit = max(bestTriBlockEmit, primEmit);
                        } else if (triAuthored) {
                            hasMaterialTri = true;
                        }
                    }
                }
            }
        }
        primIdx = nextIdx;
    }

    if (localCount == 0u || totalTriFlux <= 1e-6) {
        writeEmitterLight(idx, pAndP.xyz, 0.0, vec3(0.0), 0.0);
        return;
    }

    uint triStart = atomicAdd(lightList.triCount, localCount);
    if (triStart + localCount > MAX_EMITTER_TRIANGLES) {
        writeEmitterLight(idx, pAndP.xyz, 0.0, vec3(0.0), 0.0);
        return;
    }
    float running = 0.0;
    for (uint k = 0u; k < localCount; ++k) {
        running += localFlux[k];
        lightList.emitterTris[triStart + k] = uvec2(localPrims[k], floatBitsToUint(running));
    }

    vec3 bestPos = sumPos / totalTriFlux;
    vec3 avgColor = sumCol / max(totalArea, 1e-4);
    float reach = hasVanillaTri
        ? clamp(bestTriBlockEmit * LOCAL_LIGHT_MAX_REACH, 4.0, LOCAL_LIGHT_MAX_REACH)
        : clamp(sqrt(max(maxOf(totalTriRgb) * 4.0, 0.0)) * LOCAL_LIGHT_MAX_REACH, 4.0, LOCAL_LIGHT_MAX_REACH);
    writeEmitterLight(idx, bestPos, reach, avgColor, totalTriFlux);
    uint triFlags = localCount | ((hasMaterialTri && !hasVanillaTri) ? EMITTER_MATERIAL_BIT : 0u);
    lightList.shapes[idx] = uvec4(triFlags, triStart, floatBitsToUint(totalTriFlux), floatBitsToUint(totalArea));
    if (hasMaterialTri && !hasVanillaTri) atomicOr(lightList.hasMaterialLight, 1u);
    binLight(v, sv.primHead, idx, reach, totalTriFlux);
}
