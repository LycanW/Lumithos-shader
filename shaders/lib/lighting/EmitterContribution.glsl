#ifndef LIB_EMITTER_CONTRIBUTION_GLSL
#define LIB_EMITTER_CONTRIBUTION_GLSL

#include "/lib/surface/LabPBR.glsl"
#include "/lib/surface/SpecularResponse.glsl"

#include "/lib/lighting/EmitterGeometry.glsl"
#include "/lib/lighting/EmitterIndex.glsl"
#include "/lib/trace/VoxelTraceHit.glsl"

// Distance window of the local camera-light estimate.
float localLightWindow(float dist2, float reach) {
    if (reach <= 0.0) return 0.0;
    float r2 = dist2 / (reach * reach);
    float window = max(1.0 - r2 * r2, 0.0);
    return window * window;
}

float cameraLightShare(SceneLight light, vec3 receiver) {
    vec3 delta = light.posAndPower.xyz - receiver;
    return localLightWindow(dot(delta, delta), light.posAndPower.w);
}

float coveredHitEmission(TraceHit hit, vec3 receiver) {
    float emission = surfaceEmission(hit.pbrEmission, hit.blockEmission * hit.coverage, hit.f0, hit.albedo);
    #if EMITTER_RANGE > 0
        if (emission > 0.0 && beyondEmitterRange(hit.dist)) {
            vec3 faceNormal = hit.fromTrack2 ? vec3(0.0) : faceIndexToNormal(hit.primitive);
            if (!emitterCoversCell(hit.voxel, faceNormal, worldToVoxelPos(receiver))) return 0.0;
        }
    #endif
    return emission;
}

float specularHitEmission(TraceHit hit, vec3 receiver, float roughness) {
    float emission = coveredHitEmission(hit, receiver);
    #ifdef ENTITY_REFLECTIONS_ENABLED
        if (usesMirrorDirection(roughness)) emission += hit.heldEmission;
    #endif
    return emission;
}

// The hit stays in the traversed cell for shading. Only light queries
// follow a spanning reference back to its once-registered source.
uint emitterHitSource(TraceHit hit) {
    if (!hit.fromTrack2) return emitterFaceRef(hit.primitive);
    uvec4 m = readScenePrimMaterial(hit.primitive);
    return sceneSourceIndex(hit.primitive, m);
}

ivec3 emitterHitVoxel(TraceHit hit) {
    if (!hit.fromTrack2) return hit.voxel;
    uvec4 m = readScenePrimMaterial(hit.primitive);
    return sceneSourceCell(hit.voxel, m);
}

float emitterHitInterval(uvec4 shape, TraceHit hit, out uint interval) {
    interval = 0u;
    if ((shape.x & EMITTER_CUBE) != 0u) {
        if (hit.fromTrack2) return 0.0;
        uint face = hit.primitive;
        if ((shape.x & (1u << face)) == 0u) return 0.0;
        return float(max((shape.z >> (5u * face)) & 31u, 1u));
    }
    uint source = emitterHitSource(hit);
    uint count = shape.x & 0x00ffffffu;
    for (uint k = 0u; k < count; ++k) {
        uint index = shape.y+k;
        if (EMITTER_TRI(index).x == source || EMITTER_BACK(index) == source) {
            interval = index;
            return emitterInterval(shape.y,k);
        }
    }
    return 0.0;
}

float emitterHitMass(uvec4 shape, TraceHit hit) {
    uint interval;
    return emitterHitInterval(shape,hit,interval);
}

#endif
