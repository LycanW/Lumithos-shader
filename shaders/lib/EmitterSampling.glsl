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
    uint primitive; // PRIM_END for a cube face
};

// The camera probe uses a wider footprint. The proposal distribution
// always uses the original emissive texels, independently of evaluation.
const float CAMERA_PROBE_LOD = 1.0;

bool evaluateEmitterMaterial(EmitterSample point, float atlasLod, ivec2 specSize, out vec3 albedo, out float emission) {
    vec4 tex = textureLod(lumiBlockAtlas, point.uv, atlasLod);
    if (tex.a < 0.1) return false;
    albedo = srgbToLinear(tex.rgb * point.tint);
    float coverage = point.translucent ? tex.a : 1.0;
    bool authored;
    emission = lightTexelEmission(point.uv, specSize, point.blockEmission * coverage, albedo, authored);
    return !(emission <= 0.0 || maxOf(albedo) <= 0.0);
}

// The camera probe already selected a non-cubic light. Accept its
// descriptor directly so that path never instantiates face/atlas sampling.
EmitterSample sampleEmitterPrimitive(uvec4 shape, vec3 voxelOrigin, vec3 receiver, vec2 random) {
    EmitterSample samplePoint;
    samplePoint.inverseAreaPdf = 0.0;
    samplePoint.primitive = PRIM_END;
    uint countPart = shape.x & 0x00FFFFFFu;
    if (countPart == 0u) return samplePoint;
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
    samplePoint.primitive = emitterFront(entry.x);
    ScenePrim prim = readScenePrimitive(samplePoint.primitive);
    if ((entry.x >> EMITTER_REVERSE_SHIFT) != 0u) {
        unpackScenePrimGeo(prim.geo, prim.traversal.x, p0, e1, e2);
        if (dot(cross(e1, e2), receiver - (voxelOrigin + p0)) < 0.0) {
            samplePoint.primitive = emitterReverse(start, entry.x);
            prim = readScenePrimitive(samplePoint.primitive);
        }
    }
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
        vec2 st = vec2(u0, random.y);
        // Use the same independently rounded origin as the intersection test.
        float u = st.x - st.y;
        local = u < 0.0 ? quadAnchor(prim.geo, prim.traversal.x) + e1 * u + e2 * (st.y - 1.0)
                        : p0 + e1 * u + e2 * st.y;
        sUV = uv0 + (uv1 - uv0) * st.x + (uv2 - uv1) * st.y;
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
    return samplePoint;
}

EmitterSample sampleEmitterSurface(uint rawIdx, ivec3 voxel, vec3 receiver, vec2 random) {
    uvec4 shape = lightList.shapes[rawIdx];
    vec3 voxelOrigin = vec3(voxel);
    if ((shape.x & EMITTER_CUBE) == 0u) return sampleEmitterPrimitive(shape, voxelOrigin, receiver, random);

    EmitterSample samplePoint;
    samplePoint.inverseAreaPdf = 0.0;
    samplePoint.primitive = PRIM_END;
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
    return samplePoint;
}

#endif
