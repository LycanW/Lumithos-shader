#ifndef LIB_EMITTER_CONTRIBUTION_GLSL
#define LIB_EMITTER_CONTRIBUTION_GLSL

#include "/lib/EmitterGeometry.glsl"
#include "/lib/EmitterIndex.glsl"
#include "/fx/lib/VoxelTraceHit.glsl"

// Direct samples and indirect emitter hits share the same distance and coverage window.
float localLightWindow(float dist2, float strength) {
    float reach = clamp(strength * LOCAL_LIGHT_MAX_REACH, 4.0, LOCAL_LIGHT_MAX_REACH);
    float r2 = dist2 / (reach * reach);
    float window = max(1.0 - r2 * r2, 0.0);
    return window * window;
}

float emitterHorizonExtent(vec3 normal) {
    return 0.5 * dot(abs(normal), vec3(1.0));
}

float sampledEmitterShare(ivec3 voxel, vec3 receiver, vec3 normal, out uvec2 shape) {
    shape = uvec2(0u);
    if (!inVoxelBounds(voxel) || !inVoxelBounds(ivec3(floor(receiver)))) return 0.0;
    if (dot(vec3(voxel) + 0.5 - receiver, normal) + emitterHorizonExtent(normal) <= 0.0) return 0.0;

    uint index;
    if (!findEmitter(voxel, index)) return 0.0;
    shape = lightList.shapes[index];
    if ((shape.x & EMITTER_CUBE) != 0u) {
        shape.x = EMITTER_CUBE | frontEmitterFaces(shape.x, receiver - vec3(voxel));
    }
    if ((shape.x & ~EMITTER_CUBE) == 0u) return 0.0;

    vec4 lamp = lightList.lights[index].posAndPower;
    vec3 delta = lamp.xyz - receiver;
    return localLightWindow(dot(delta, delta), lamp.w);
}

bool directLightCovers(ivec3 voxel, vec3 receiver, vec3 normal) {
    uvec2 shape;
    return sampledEmitterShare(voxel, worldToVoxelPos(receiver), normal, shape) > 0.0;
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

// Mirrors see the emitting surface. Rough reflections receive held light
// through the direct lobe instead. Neither uses the diffuse NEE share.
float specularHitEmission(TraceHit hit, vec3 receiver, float roughness) {
    float emission = coveredHitEmission(hit, receiver);
    #ifdef ENTITY_REFLECTIONS_ENABLED
        if (usesMirrorDirection(roughness)) emission += hit.heldEmission;
    #endif
    return emission;
}

vec3 indirectHitEmission(TraceHit hit, vec3 receiver, vec3 normal) {
    float emission = coveredHitEmission(hit, receiver);
    if (emission <= 0.0) return vec3(0.0);

    if (hit.blockEmission > 0.0 || (!hit.fromTrack2 && hit.pbrEmission > 0.0)) {
        uvec2 shape;
        float share = sampledEmitterShare(hit.voxel, worldToVoxelPos(receiver), normal, shape);
        if (share > 0.0) {
            bool cube = (shape.x & EMITTER_CUBE) != 0u;
            if (hit.fromTrack2 && !cube) {
                // The light table covers the primitive prefix searched by diffuse rays.
                vec3 local = worldToVoxelPos(hit.worldPos) - vec3(hit.voxel);
                if (inEmitterCell(local, hit.normal)) emission *= 1.0 - share;
            } else if (!hit.fromTrack2 && cube && (shape.x & (1u << normalToFaceIndex(hit.normal))) != 0u) {
                emission *= 1.0 - share;
            }
        }
    }
    return hit.albedo * (emission * EMISSIVE_SCALE);
}

#endif
