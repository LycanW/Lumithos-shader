#ifndef LUMI_REFLECTION_EXIT_GLSL
#define LUMI_REFLECTION_EXIT_GLSL

#include "/lib/environment/Atmosphere.glsl"
#include "/lib/trace/VoxelTraceHit.glsl"

// Keep attenuation separate from the environment weight. Screen hits
// beyond the grid need the first, but must never inherit the second.
struct ReflectionExit {
    vec3 throughput;
    float visibility;
};

ReflectionExit untracedReflectionExit(float skyLight) {
    return ReflectionExit(vec3(1.0), reflectionSkyVisibility(skyLight));
}

#ifdef LUMITHOS_OVERWORLD
// Test for open air along the segment, including on downward rays. Follow
// the same empty boxes as the tracer. A roof over a long tunnel prevents
// its length alone from promoting an uncertain exit to visible sky.
float openColumn(vec3 pos) {
    ivec3 cell = ivec3(floor(pos));
    if (!inVoxelBounds(cell)) return 0.0;
    while (cell.y < VOXEL_RES_Y) {
        uint data = texelFetch(voxelGridTex, cell, 0).r;
        if ((data & (CELL_TERRAIN | CELL_ENTITY)) != 0u) return 0.0;
        cell.y = max(cell.y + 1, voxelNodeExit(cell, ivec3(1), data).y);
    }
    return 1.0;
}

// Keep the anchors on the ray as the grid moves. The last anchor fades
// in over the following brick so a one-cell change in coverage is gradual.
float openAirEvidence(vec3 start, vec3 dir, float span) {
    const float spacing = 4.0; // one occupancy brick
    if (span <= spacing) return 0.0;
    float bricks = span / spacing;
    float last = floor(bricks) * spacing;
    float a = last > spacing ? openColumn(start + (last - spacing) * dir) : 0.0;
    float b = openColumn(start + last * dir);
    return mix(a, b, smoothstep(0.0, 1.0, fract(bricks)));
}
#endif

float reflectionExitVisibility(float skyLight, vec3 origin, vec3 dir, float exitDistance, bool airPath) {
    float prior = reflectionSkyVisibility(skyLight);
    #ifdef LUMITHOS_OVERWORLD
        if (!airPath || prior >= 1.0 || exitDistance <= 0.0) return prior;
        vec3 start = worldToVoxelPos(origin);
        float entry = 0.0;
        // Only an outside origin needs the entry distance. Recover it here
        // rather than carrying it through every traversal and material hit.
        if (!inVoxelBounds(ivec3(floor(start)))) {
            float unused;
            vec3 nearPlanes = voxelGridNearPlanes(start, 1.0 / voxelSafeDirection(dir), unused);
            entry = max(maxOf(nearPlanes), 0.0);
            if (entry >= 1.0 || exitDistance <= entry) return prior;
            start += entry * dir;
        }
        float span = exitDistance - entry;
        float confidence = openAirEvidence(start, dir, span);
        // A ray may pass through open space before travelling beneath an
        // unrelated overhang. A covered tunnel offers neither observation.
        if (confidence < 1.0) {
            confidence = max(confidence, openAirEvidence(start, dir, 0.5 * span));
        }
        // Reduce confidence for the first unobserved cell of an outside ray.
        return mix(prior, 1.0, confidence * (1.0 - smoothstep(0.0, 1.0, entry)));
    #else
        return prior;
    #endif
}
#endif
