#ifndef LIB_CHUNK_TRACE_PAYLOAD
#define LIB_CHUNK_TRACE_PAYLOAD

struct ChunkPackedHit {
    vec4 normalAndDistance;
    vec4 albedoAndRoughness;
    vec4 throughputAndF0;
    vec4 material;
    uvec4 state;
};
layout(std430, binding = 10) buffer ChunkTracePayload {
    ChunkPackedHit records[];
} chunkTracePayload;

uint chunkTracePixelIndex(ivec2 px) {
    return uint(px.x + px.y * int(screenSize().x));
}

void storeChunkTrace(ivec2 px, TraceHit hit) {
    ChunkPackedHit entry;
    entry.normalAndDistance = vec4(hit.normal, hit.dist);
    entry.albedoAndRoughness = vec4(hit.albedo, hit.roughness);
    entry.throughputAndF0 = vec4(hit.throughput, hit.f0);
    entry.material = vec4(hit.pbrEmission, hit.blockEmission, hit.coverage, hit.skyLight);
    uint voxel = inVoxelBounds(hit.voxel) ? voxelLinearIndex(hit.voxel) : 0x003fffffu;
    entry.state = uvec4(voxel | (uint(hit.hit) << 22u) | (uint(hit.exitedGrid) << 23u)
                       | (uint(hit.fromTrack2) << 24u), 0u, 0u, 0u);
#ifdef ENTITY_REFLECTIONS_ENABLED
    entry.state.y = floatBitsToUint(hit.heldEmission);
#endif
#ifdef ENTITY_REFLECTION_HISTORY
    entry.state.z = hit.entityPose;
#endif
    chunkTracePayload.records[chunkTracePixelIndex(px)] = entry;
}

TraceHit loadChunkTrace(ivec2 px, vec3 origin, vec3 direction) {
    ChunkPackedHit entry = chunkTracePayload.records[chunkTracePixelIndex(px)];
    TraceHit hit;
    hit.normal = entry.normalAndDistance.xyz;
    hit.dist = entry.normalAndDistance.w;
    hit.albedo = entry.albedoAndRoughness.rgb;
    hit.roughness = entry.albedoAndRoughness.w;
    hit.throughput = entry.throughputAndF0.rgb;
    hit.f0 = entry.throughputAndF0.w;
    hit.pbrEmission = entry.material.x;
    hit.blockEmission = entry.material.y;
    hit.coverage = entry.material.z;
    hit.skyLight = entry.material.w;
    hit.hit = (entry.state.x & (1u << 22u)) != 0u;
    hit.exitedGrid = (entry.state.x & (1u << 23u)) != 0u;
    hit.fromTrack2 = (entry.state.x & (1u << 24u)) != 0u;
    uint voxel = entry.state.x & 0x003fffffu;
    const uint width = uint(VOXEL_RES_XZ);
    hit.voxel = voxel == 0x003fffffu ? ivec3(-1)
        : ivec3(int(voxel % width), int(voxel / (width * width)), int(voxel / width % width));
    vec3 signedEpsilon = mix(vec3(-1e-6), vec3(1e-6), greaterThanEqual(direction, vec3(0.0)));
    vec3 safeDir = mix(direction, signedEpsilon, lessThan(abs(direction), vec3(1e-6)));
    hit.worldPos = hit.dist == 0.0 ? origin : (hit.exitedGrid || hit.dist == 1e6 ? vec3(0.0)
        : voxelToWorldPos(worldToVoxelPos(origin) + safeDir * hit.dist));
#ifdef ENTITY_REFLECTIONS_ENABLED
    hit.heldEmission = uintBitsToFloat(entry.state.y);
#endif
#ifdef ENTITY_REFLECTION_HISTORY
    hit.entityPose = entry.state.z;
#endif
    return hit;
}
#endif
