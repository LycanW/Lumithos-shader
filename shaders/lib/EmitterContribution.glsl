#ifndef LIB_EMITTER_CONTRIBUTION_GLSL
#define LIB_EMITTER_CONTRIBUTION_GLSL

#include "/lib/EmitterGeometry.glsl"
#include "/lib/EmitterIndex.glsl"
#include "/fx/lib/VoxelTraceHit.glsl"

// Direct samples and indirect emitter hits share the same distance and coverage window.
float localLightWindow(float dist2, float reach) {
    if (reach <= 0.0) return 0.0;
    float r2 = dist2 / (reach * reach);
    float window = max(1.0 - r2 * r2, 0.0);
    return window * window;
}

float emitterHorizonExtent(vec3 normal) {
    return 0.5 * dot(abs(normal), vec3(1.0));
}

float sampledEmitterShare(ivec3 voxel, vec3 receiver, vec3 normal, out uvec4 shape) {
    shape = uvec4(0u);
    if (!inVoxelBounds(voxel) || !inVoxelBounds(ivec3(floor(receiver)))) return 0.0;
    if (dot(vec3(voxel) + 0.5 - receiver, normal) + emitterHorizonExtent(normal) <= 0.0) return 0.0;

    uint index;
    if (!findEmitter(voxel, index)) return 0.0;
    shape = lightList.shapes[index];
    if ((shape.x & EMITTER_CUBE) != 0u) {
        shape.x = (shape.x & ~63u) | frontEmitterFaces(shape.x & 63u, receiver - vec3(voxel));
    }
    if ((shape.x & 0x00FFFFFFu) == 0u) return 0.0;

    vec4 lamp = lightList.lights[index].posAndPower;
    vec3 delta = lamp.xyz - receiver;
    return localLightWindow(dot(delta, delta), lamp.w);
}

bool directLightCovers(ivec3 voxel, vec3 receiver, vec3 normal) {
    uvec4 shape;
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

// Only primitives with a nonempty interval in the direct sampler are covered.
// The traced prefix can also contain rejected, undersampled or over-budget faces.
bool emitterIncludesPrimitive(uvec4 shape, uint primitive) {
    uint count = shape.x & 0x00FFFFFFu;
    float lower = 0.0;
    for (uint k = 0u; k < count; ++k) {
        uvec2 entry = EMITTER_TRI(shape.y + k);
        float upper = uintBitsToFloat(entry.y);
        if (entry.x == primitive) return upper > lower;
        lower = upper;
    }
    return false;
}

vec3 indirectHitEmission(TraceHit hit, vec3 receiver, vec3 normal) {
    float emission = coveredHitEmission(hit, receiver);
    if (emission <= 0.0) return vec3(0.0);

    // Both Track 1 and Track 2 pure-material emitters now enter the unified light table.
    if (hit.blockEmission > 0.0 || hit.pbrEmission > 0.0) {
        uvec4 shape;
        float share = sampledEmitterShare(hit.voxel, worldToVoxelPos(receiver), normal, shape);
        if (share > 0.0) {
            bool cube = (shape.x & EMITTER_CUBE) != 0u;
            if (hit.fromTrack2 && !cube) {
                vec3 local = worldToVoxelPos(hit.worldPos) - vec3(hit.voxel);
                if (inEmitterCell(local, hit.normal) && emitterIncludesPrimitive(shape, hit.primitive))
                    emission *= 1.0 - share;
            } else if (!hit.fromTrack2 && cube && (shape.x & (1u << normalToFaceIndex(hit.normal))) != 0u) {
                emission *= 1.0 - share;
            }
        }
    }
    return hit.albedo * (emission * EMISSIVE_SCALE);
}

#endif
