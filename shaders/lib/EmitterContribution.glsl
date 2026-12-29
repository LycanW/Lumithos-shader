#ifndef LIB_EMITTER_CONTRIBUTION_GLSL
#define LIB_EMITTER_CONTRIBUTION_GLSL

#include "/lib/EmitterGeometry.glsl"
#include "/lib/EmitterIndex.glsl"
#include "/fx/lib/VoxelTraceHit.glsl"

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
            vec3 faceNormal = hit.fromTrack2 ? vec3(0.0) : hit.normal;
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

// Geometry registered for this emitter. The hit voxel alone is not
// sufficient: other primitives may occupy it. The CDF can also contain
// zero-width intervals after summing lights with very different fluxes.
float emitterHitMass(uvec4 shape, TraceHit hit) {
    if ((shape.x & EMITTER_CUBE) != 0u) {
        if (hit.fromTrack2) return 0.0;
        uint face = normalToFaceIndex(hit.normal);
        if ((shape.x & (1u << face)) == 0u) return 0.0;
        return float(max((shape.z >> (5u * face)) & 31u, 1u));
    }
    if (!hit.fromTrack2) return 0.0;
    vec3 local = worldToVoxelPos(hit.worldPos) - vec3(hit.voxel);
    if (!inEmitterCell(local, hit.normal)) return 0.0;
    uint count = shape.x & 0x00ffffffu;
    float lower = 0.0;
    for (uint k = 0u; k < count; ++k) {
        uvec2 entry = EMITTER_TRI(shape.y + k);
        float upper = uintBitsToFloat(entry.y);
        if (emitterFront(entry.x) == hit.primitive || emitterReverse(shape.y, entry.x) == hit.primitive)
            return max(upper - lower, 0.0);
        lower = upper;
    }
    return 0.0;
}

#endif
