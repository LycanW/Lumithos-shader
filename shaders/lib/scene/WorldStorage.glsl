#ifndef LUMI_WORLD_STORAGE_GLSL
#define LUMI_WORLD_STORAGE_GLSL

// ---- Track 1: Direct-Addressed 6-Face Full-Cube Surface Pool (32 bytes/voxel, ZERO spinlocks!) ----
struct SurfaceVoxel {
    uint face[6];    // +X, -X, +Y, -Y, +Z, -Z
    uint tintAndSky; // rgb8 tint | sky4 << 24 | flags4 << 28
    uint primHead;   // Low 21 bits: primitive head or PRIM_END. High bits: see EmitterStorage.glsl.
};

#include "/lib/scene/VoxelSceneAccess.glsl"

layout(std430, binding = 0) REFLECTION_GEOMETRY_ACCESS buffer SurfacePoolBuffer {
    SurfaceVoxel surfaces[];
} surfacePool;

// Keep runtime face indexing on the SSBO. Copying face[6] to a private
// array before indexing it is costly in the path-tracing kernels.
uint readSurfaceFace(uint slot, uint face) {
    return surfacePool.surfaces[slot].face[face];
}

SurfaceVoxel readSurface(uint slot) {
    SurfaceVoxel sv = surfacePool.surfaces[slot];
    sv.primHead &= PRIM_END;
    return sv;
}

uint voxelLinearIndex(ivec3 v) {
    return voxelNodeIndex(v, VOXEL_RES_XZ);
}

#include "/lib/scene/VoxelPrimitivePool.glsl"

#include "/lib/scene/EntityStorage.glsl"
#ifdef ENTITY_REFLECTIONS_ENABLED
    #include "/lib/scene/EntityPatch.glsl"
#endif

// Entities occupy the tail of the shared buffer when their reflections are enabled.
uint terrainPrimitiveCapacity() {
    uint capacity = primitiveCapacity();
#ifdef ENTITY_REFLECTIONS_ENABLED
    return capacity - min(capacity, MAX_ENTITY_PRIMITIVES);
#else
    return capacity;
#endif
}

#endif
