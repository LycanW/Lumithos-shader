#ifndef LIB_EMITTER_SAMPLING_GLSL
#define LIB_EMITTER_SAMPLING_GLSL

#include "/lib/core/Color.glsl"
#ifndef LUMI_TRACE_VISIBILITY
#error Emitter sampling requires a visibility segment in the pass
#endif
#include "/lib/trace/Raytrace.glsl"
#include "/lib/lighting/EmitterContribution.glsl"
#include "/lib/lighting/EmitterTextureSampling.glsl"
#include "/lib/lighting/EmitterMaterial.glsl"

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
    EmitterMaterial m = EmitterMaterial(point.uv,point.tint,point.blockEmission,point.translucent);
    emission = readEmitterMaterial(m,atlasLod,specSize,albedo);
    return emission > 0.0;
}

EmitterSample sampleEmitterFace(ivec3 voxel, uint face, vec2 random, float invFacePickPdf, uint pdf, float atlasLod) {
    float factor;
    vec2 st = drawEmitterST(pdf,false,random,factor);
    vec3 n = faceIndexToNormal(face), t, b;
    faceBasis(face,t,b);
    uint slot = voxelLinearIndex(voxel);
    EmitterMaterial m = emitterFaceMaterial(readSurfaceFace(slot,face),surfacePool.surfaces[slot].tintAndSky,st,atlasLod);
    vec3 point = vec3(voxel) + 0.5 + n*0.5 + t*(st.x-0.5) + b*(st.y-0.5);
    return EmitterSample(point,n,m.uv,m.tint,m.block,invFacePickPdf*factor,m.translucent,PRIM_END);
}

// An irregular distribution may also contain complete faces from the
// same voxel. Its intervals share a single PDF with the reverse lookup.
EmitterSample sampleEmitterPrimitive(uvec4 shape, vec3 voxelOrigin, vec3 receiver, vec2 random, float atlasLod) {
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

    float lower = emitterLower(start,lo);
    uvec2 entry = EMITTER_TRI(start + lo);
    float triFlux = uintBitsToFloat(entry.y) - lower;
    if (triFlux <= 0.0) return samplePoint;
    float u0 = clamp((draw - lower)/triFlux,0.0,0.99999994);
    if ((entry.x & EMITTER_CUBE) != 0u) {
        uint face = entry.x & 7u;
        if (frontEmitterFaces(1u<<face,receiver-voxelOrigin) == 0u) return samplePoint;
        return sampleEmitterFace(ivec3(voxelOrigin),face,vec2(u0,random.y),totalFlux/triFlux,INTERVAL_DENSITY(start+lo),atlasLod);
    }
    vec3 p0, e1, e2;
    vec2 uv0, uv1, uv2;
    uint nextIndex;
    samplePoint.primitive = entry.x;
    ScenePrim prim = readScenePrimitive(samplePoint.primitive);
    uint back = EMITTER_BACK(start + lo);
    if (back != PRIM_END) {
        unpackScenePrimGeo(prim.geo, prim.traversal.x, p0, e1, e2);
        if (dot(cross(e1, e2), receiver - (voxelOrigin + p0)) < 0.0) {
            samplePoint.primitive = back;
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
    float factor;
    vec2 st = drawEmitterST(INTERVAL_DENSITY(start+lo),!isQuad,vec2(u0,random.y),factor);
    vec3 local = p0 + e1 * (isQuad ? st.x-st.y : st.x) + e2 * st.y;
    vec2 sUV = emitterMappedUV(uv0,uv1,uv2,isQuad,st);
    inversePdf *= factor;
    vec3 normal = crossN / crossLen;
    if (sharedMaterial(prim.material) && !inVoxelBounds(ivec3(floor(voxelOrigin + local - normal*0.00001))))
        return samplePoint;

    samplePoint.position = voxelOrigin + local;
    samplePoint.normal = normal;
    samplePoint.uv = sUV;
    samplePoint.inverseAreaPdf = inversePdf;
    return samplePoint;
}

EmitterSample sampleEmitterSurface(uint rawIdx, ivec3 voxel, vec3 receiver, vec2 random) {
    uvec4 shape = lightList.shapes[rawIdx];
    vec3 voxelOrigin = vec3(voxel);
    if ((shape.x & EMITTER_CUBE) == 0u) return sampleEmitterPrimitive(shape, voxelOrigin, receiver, random, 0.0);

    EmitterSample samplePoint;
    samplePoint.inverseAreaPdf = 0.0;
    samplePoint.primitive = PRIM_END;
    uint faces = frontEmitterFaces(shape.x & 63u, receiver - voxelOrigin);
    if (faces == 0u) return samplePoint;
    // A receiver can see at most one side of each axis. Empty
    // slots have zero weight and emitting slots are always positive.
    uvec3 sides;
    vec3 w = frontFaceWeights(faces,shape.z,sides);
    float totalW = w.x + w.y + w.z;
    float drawW = clamp(random.x,0.0,0.99999994)*totalW;
    uint a = drawW < w.x ? 0u : (drawW < w.x + w.y ? 1u : 2u);
    uint face = sides[a];
    float faceW = w[a];
    drawW -= (a == 0u ? 0.0 : (a == 1u ? w.x : w.x + w.y));
    vec2 st = vec2(clamp(drawW/faceW,0.0,0.99999994),random.y);
    return sampleEmitterFace(voxel,face,st,totalW/faceW,FACE_DENSITY(rawIdx,face),0.0);
}

#endif
