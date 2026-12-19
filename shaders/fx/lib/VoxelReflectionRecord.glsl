#ifndef LIB_VOXEL_REFLECTION_RECORD_GLSL
#define LIB_VOXEL_REFLECTION_RECORD_GLSL

#include "/fx/lib/VoxelTraceHit.glsl"

const uint VGR_GRID_EXIT = PRIM_END + 1u;
const uint VGR_INSIDE = PRIM_END + 2u;
const uint VGR_STEP_LIMIT = PRIM_END + 3u;

// A compact, full-precision payload. The low 24 bits of slotFace are the voxel slot.
// Only a cube needs the entry face. Triangle UV and normal are resolved from the winning primitive.
struct VoxelHitRecord {
    uint winner;
    uint slotFace;
    float distance;
    float transR;
    float transG;
    float transB;
};

VoxelHitRecord makeVoxelHitRecord(uint winner, uint slotFace, float distance, vec3 throughput) {
    return VoxelHitRecord(winner, slotFace, distance, throughput.r, throughput.g, throughput.b);
}

#if defined(LUMI_VGR_RECORD_SHADE) || defined(LUMI_TRANSLUCENT_VGR_RECORD)
TraceHit resolveVoxelHitRecord(VoxelHitRecord record, vec3 rayOrig, vec3 rayDir, float atlasLod) {
    uint winner = record.winner;
    vec3 throughput = vec3(record.transR, record.transG, record.transB);
    TraceHit miss = makeMissHit();
    miss.throughput = throughput;
    if (winner == PRIM_END || winner == VGR_GRID_EXIT) {
        miss.exitedGrid = winner == VGR_GRID_EXIT;
        return miss;
    }
    vec3 safeDir = voxelSafeDirection(rayDir);
    if (winner == VGR_INSIDE) {
        miss.hit = true;
        miss.dist = 0.0;
        miss.worldPos = rayOrig;
        miss.normal = -safeDir;
        miss.skyLight = 0.0;
        return miss;
    }
    vec3 vOrigin = worldToVoxelPos(rayOrig);
    float bestT = record.distance;
    if (winner == VGR_STEP_LIMIT) {
        miss.worldPos = voxelToWorldPos(vOrigin + safeDir * bestT);
        miss.dist = bestT;
        return miss;
    }
    uint slot = record.slotFace & 0xffffffu;
    ivec3 vCoord = ivec3(slot % VOXEL_RES_XZ, slot / (VOXEL_RES_XZ * VOXEL_RES_XZ),
                        (slot / VOXEL_RES_XZ) % VOXEL_RES_XZ);
    uint tintAndSky = surfacePool.surfaces[slot].tintAndSky;
    vec2 invAtlasSize = 1.0 / vec2(max(textureSize(colortex14, 0), ivec2(1)));
    return resolveVoxelSurfaceHit(winner, record.slotFace >> 24u, vCoord, tintAndSky, vOrigin, safeDir,
                                  bestT, throughput, atlasLod, invAtlasSize, true);
}
#endif
#endif
