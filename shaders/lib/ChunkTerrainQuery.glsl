#ifndef LIB_CHUNK_TERRAIN_QUERY_GLSL
#define LIB_CHUNK_TERRAIN_QUERY_GLSL

uniform accelerationStructureEXT iris_terrainScene;

// Iris publishes one address per TLAS instance. Each vertex keeps Sodium's packed
// UV and tint, Iris's block attribute, and the light, emission and pass fields.
layout(std430, binding = 8) readonly buffer IrisChunkMaterialTable {
    float subtexelStep;
    uint instanceCount;
    uvec2 addresses[];
} irisChunkMaterialTable;
layout(buffer_reference, std430, buffer_reference_align = 16) readonly buffer IrisChunkMaterialVertices {
    uvec4 words[];
};

void readChunkMaterialVertices(uint instance, uint primitive, out uvec4 material[3]) {
    IrisChunkMaterialVertices source = IrisChunkMaterialVertices(irisChunkMaterialTable.addresses[instance]);
    uint first = (primitive >> 1u) * 4u;
    uvec3 corner = (primitive & 1u) == 0u ? uvec3(0u, 1u, 2u) : uvec3(2u, 3u, 0u);
    material[0] = source.words[first + corner.x];
    material[1] = source.words[first + corner.y];
    material[2] = source.words[first + corner.z];
}

vec2 decodeChunkMaterialUv(uint packedUv, vec2 shrink) {
    uvec2 packed = uvec2(packedUv, packedUv >> 16u) & 65535u;
    vec2 bias = mix(vec2(-1.0), vec2(1.0), notEqual(packed >> 15u, uvec2(0u)));
    return vec2(packed & 32767u) * (1.0 / 32768.0) + bias * shrink;
}

#ifdef TRACE_TERRAIN_CHUNKS
#include "/lib/TerrainTriangle.glsl"

vec3 chunkTerrainQueryOffset() {
    // The TLAS origin is snapped to 1024 blocks in Iris. Subtract the voxel-grid origin before adding local vertices.
    return vec3(cameraPositionInt & 1023) - vec3(VOXEL_RES_XZ / 2, VOXEL_RES_Y / 2, VOXEL_RES_XZ / 2);
}

bool readChunkTerrainCandidate(rayQueryEXT query, ivec3 cell, vec3 gridOffset, vec2 uvShrink,
                               out vec3 e1, out vec3 e2, out vec2 uv0, out vec2 uv1, out vec2 uv2,
                               out vec3 tint, out float emission, out bool translucent, out bool water) {
    uint instance = rayQueryGetIntersectionInstanceCustomIndexEXT(query, false);
    uint primitive = rayQueryGetIntersectionPrimitiveIndexEXT(query, false);
    uvec4 material[3];
    readChunkMaterialVertices(instance, primitive, material);
    translucent = (material[0].w & 0x01000000u) != 0u;
    water = translucent && ((material[0].z >> 1u) == 10002u);

    vec3 vertices[3];
    rayQueryGetIntersectionTriangleVertexPositionsEXT(query, false, vertices);
    vec3 offset = rayQueryGetIntersectionObjectToWorldEXT(query, false)[3] - gridOffset;
    vec3 first = vertices[0] + offset;
    vec3 second = vertices[1] + offset;
    vec3 third = vertices[2] + offset;
    e1 = vertices[1] - vertices[0];
    e2 = vertices[2] - vertices[0];
    vec3 rawNormal = cross(e1, e2);
    float area = length(rawNormal);
    if (area < 1e-5 || maxOf(abs(e1)) > 1.99 || maxOf(abs(e2)) > 1.99) return false;
    vec3 normal = rawNormal / area;

    ivec3 owner;
    vec3 localSum;
    if (classifyTerrainFace(first, second, third, normal, water, owner, localSum)) {
        vec3 tangent, bitangent;
        faceBasis(normalToFaceIndex(normal), tangent, bitangent);
        float sSum = dot(localSum, abs(tangent));
        float tSum = dot(localSum, abs(bitangent));
        float sum = sSum + tSum;
        if (sum > 3.5 || (sum >= 2.5 && sSum < tSum)) return false;
        float determinant = dot(e1, tangent) * dot(e2, bitangent) - dot(e2, tangent) * dot(e1, bitangent);
        if (abs(determinant) > 1e-4) return false;
    }

    ivec3 lo, hi;
    triangleVoxelRange(min(first, min(second, third)), max(first, max(second, third)), normal, false, lo, hi);
    if (any(lessThan(cell, lo)) || any(greaterThan(cell, hi))) return false;
    if (maxOf(abs(first - vec3(cell))) > 1.99 ||
        abs(dot(vec3(cell) + 0.5 - first, normal)) > triangleVoxelPlaneLimit(normal)) return false;

    uv0 = unpackUnorm2x16(packUnorm2x16(decodeChunkMaterialUv(material[0].x, uvShrink)));
    uv1 = unpackUnorm2x16(packUnorm2x16(decodeChunkMaterialUv(material[1].x, uvShrink)));
    uv2 = unpackUnorm2x16(packUnorm2x16(decodeChunkMaterialUv(material[2].x, uvShrink)));
    vec3 meanTint = (unpackUnorm4x8(material[0].y) + unpackUnorm4x8(material[1].y) + unpackUnorm4x8(material[2].y)).rgb / 3.0;
    tint = unpackUnorm4x8(packUnorm4x8(vec4(meanTint, 0.0))).rgb;
    uint a = (material[0].w >> 16u) & 255u;
    uint b = (material[1].w >> 16u) & 255u;
    uint c = (material[2].w >> 16u) & 255u;
    emission = water ? 0.0 : float(min(15u, max(a, max(b, c)))) * (1.0 / 15.0);
    return true;
}
#endif

#endif
