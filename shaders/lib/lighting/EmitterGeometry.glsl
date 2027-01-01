#ifndef LIB_EMITTER_GEOMETRY_GLSL
#define LIB_EMITTER_GEOMETRY_GLSL

#include "/lib/scene/SceneGeo.glsl"

const float EMITTER_CELL_EPSILON = 1e-4;

float emitterPrimitiveArea(float crossLength, bool isQuad) {
    return (isQuad ? 1.0 : 0.5) * crossLength;
}

// Inverse primitive-selection probability times area. The surface
// proposal contributes its own density relative to uniform area.
float emitterPrimitiveInversePdf(float area, float totalFlux, float primitiveFlux) {
    if (area <= 0.0 || primitiveFlux <= 0.0) return 0.0;
    return area * (totalFlux / primitiveFlux);
}

bool beyondEmitterRange(float distance) {
    return EMITTER_RANGE > 0 && distance > float(EMITTER_RANGE);
}

#if EMITTER_RANGE > 0
bool emitterCoversCell(ivec3 voxel, vec3 faceNormal, vec3 receiver) {
    // A full cube emits from a face. Irregular emitters use the owning voxel as their bounds.
    vec3 sourceMin = vec3(voxel) + max(faceNormal, vec3(0.0));
    vec3 sourceMax = vec3(voxel) + 1.0 + min(faceNormal, vec3(0.0));
    vec3 receiverMin = floor(receiver);
    vec3 gap = max(max(sourceMin - (receiverMin + 1.0), receiverMin - sourceMax), vec3(0.0));
    return dot(gap, gap) <= float(EMITTER_RANGE * EMITTER_RANGE);
}
#endif

uint frontEmitterFaces(uint faceMask, vec3 receiverLocal) {
    uint facing = 0u;
    if (receiverLocal.x > 1.0) facing |= 1u;
    if (receiverLocal.x < 0.0) facing |= 2u;
    if (receiverLocal.y > 1.0) facing |= 4u;
    if (receiverLocal.y < 0.0) facing |= 8u;
    if (receiverLocal.z > 1.0) facing |= 16u;
    if (receiverLocal.z < 0.0) facing |= 32u;
    return facing & faceMask;
}


// For a given receiver the opposing pair contributes at most one
// weight. packFaceWeights reserves zero for an absent source.
vec3 frontFaceWeights(uint faces, uint packedW, out uvec3 sides) {
    uvec3 pair = (uvec3(faces) >> uvec3(0,2,4)) & 3u;
    sides = uvec3(0,2,4) + (pair >> 1u);
    uvec3 weights = (uvec3(packedW) >> (sides*5u)) & 31u;
    return vec3(weights * min(pair,uvec3(1u)));
}

#endif
