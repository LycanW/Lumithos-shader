#ifndef LIB_CHUNK_RAY_EVENTS_GLSL
#define LIB_CHUNK_RAY_EVENTS_GLSL

#include "/lib/ChunkTerrainQuery.glsl"

const int CHUNK_FILTER_CAPACITY = 4;
const uint CHUNK_NO_CELL = 0xffffffffu;

struct ChunkRayEvents {
    uint solidCell;
    float solidT;
    vec3 edge1;
    vec3 edge2;
    vec2 uv;
    vec4 colorAndCoverage;
    float emission;
    uvec4 filterCells;
    vec4 filterT;
    vec4 filterR;
    vec4 filterG;
    vec4 filterB;
    float overflowT;
};

ChunkRayEvents emptyChunkRayEvents(float endT) {
    ChunkRayEvents r;
    r.solidCell = CHUNK_NO_CELL;
    r.solidT = endT;
    r.filterCells = uvec4(CHUNK_NO_CELL);
    r.filterT = vec4(endT);
    r.overflowT = endT;
    return r;
}

void saveChunkFilter(inout ChunkRayEvents event, uint cell, float t, vec3 attenuation) {
    for (int k = 0; k < CHUNK_FILTER_CAPACITY; k++) {
        if (event.filterCells[k] == cell) {
            if (t < event.filterT[k]) {
                event.filterT[k] = t;
                event.filterR[k] = attenuation.r;
                event.filterG[k] = attenuation.g;
                event.filterB[k] = attenuation.b;
            }
            return;
        }
    }
    int slot = 0;
    for (int k = 1; k < CHUNK_FILTER_CAPACITY; k++) {
        if (event.filterT[k] > event.filterT[slot]) slot = k;
    }
    if (t >= event.filterT[slot]) {
        event.overflowT = min(event.overflowT, t);
        return;
    }
    if (event.filterCells[slot] != CHUNK_NO_CELL) event.overflowT = min(event.overflowT, event.filterT[slot]);
    event.filterCells[slot] = cell;
    event.filterT[slot] = t;
    event.filterR[slot] = attenuation.r;
    event.filterG[slot] = attenuation.g;
    event.filterB[slot] = attenuation.b;
}

bool chunkTerrainTrack1(vec3 first, vec3 second, vec3 third, vec3 edge1, vec3 edge2, vec3 normal, bool water) {
    ivec3 owner;
    vec3 localSum;
    if (!classifyTerrainFace(first, second, third, normal, water, owner, localSum)) return false;
    vec3 tangent, bitangent;
    faceBasis(normalToFaceIndex(normal), tangent, bitangent);
    float s = dot(localSum, abs(tangent));
    float t = dot(localSum, abs(bitangent));
    if (s + t > 3.5 || (s + t >= 2.5 && s < t)) return true;
    float determinant = dot(edge1, tangent) * dot(edge2, bitangent) - dot(edge2, tangent) * dot(edge1, bitangent);
    return abs(determinant) > 1e-4;
}

uint chunkCandidateCell(vec3 rayOrigin, vec3 invDir, vec3 first, vec3 second, vec3 third, vec3 normal,
                        float firstStepT, float hitT, out bool multipleCells) {
    ivec3 lo, hi;
    triangleVoxelRange(min(first, min(second, third)), max(first, max(second, third)), normal, false, lo, hi);
    uint selectedCell = CHUNK_NO_CELL;
    float nearestEntry = 1e20;
    multipleCells = false;
    float planeLimit = triangleVoxelPlaneLimit(normal);
    for (int z = lo.z; z <= hi.z; z++) {
        for (int y = lo.y; y <= hi.y; y++) {
            for (int x = lo.x; x <= hi.x; x++) {
                ivec3 cell = ivec3(x, y, z);
                vec3 local0 = first - vec3(cell);
                if (maxOf(abs(local0)) > 1.99 || abs(dot(vec3(0.5) - local0, normal)) > planeLimit) continue;
                vec3 firstSide = (vec3(cell) - rayOrigin) * invDir;
                vec3 lastSide = (vec3(cell) + 1.0 - rayOrigin) * invDir;
                float enter = maxOf(min(firstSide, lastSide));
                float leave = minOf(max(firstSide, lastSide));
                if (leave + 1e-4 < max(enter, firstStepT) || hitT >= leave + 1e-3) continue;
                uint slot = voxelLinearIndex(cell);
                if ((surfacePool.surfaces[slot].primHead & PRIM_END) == PRIM_END) continue;
                multipleCells = multipleCells || selectedCell != CHUNK_NO_CELL;
                if (enter < nearestEntry) {
                    nearestEntry = enter;
                    selectedCell = slot;
                }
            }
        }
    }
    return selectedCell;
}

ChunkRayEvents queryChunkRay(vec3 rayOrigin, vec3 direction, vec3 invDir, ivec3 stepPos,
                             float firstStepT, vec3 gridOffset, vec2 uvShrink, float lod, bool passTranslucent) {
    vec3 farSide = vec3(VOXEL_RES_XZ, VOXEL_RES_Y, VOXEL_RES_XZ) * vec3(stepPos);
    float endT = minOf((farSide - rayOrigin) * invDir) + 1e-3;
    ChunkRayEvents event = emptyChunkRayEvents(endT);
    float startT = max(1e-4, firstStepT - 7.0);
    if (endT <= startT) return event;

    rayQueryEXT query;
    rayQueryInitializeEXT(query, iris_terrainScene, gl_RayFlagsNoOpaqueEXT, 1u,
                          rayOrigin + gridOffset, startT, direction, endT);
    while (rayQueryProceedEXT(query)) {
        float t = rayQueryGetIntersectionTEXT(query, false);
        if (t >= event.solidT) continue;
        uint instance = rayQueryGetIntersectionInstanceCustomIndexEXT(query, false);
        uint primitive = rayQueryGetIntersectionPrimitiveIndexEXT(query, false);
        IrisChunkMaterialVertices source = IrisChunkMaterialVertices(irisChunkMaterialTable.addresses[instance]);
        uint quad = (primitive >> 1u) * 4u;
        uvec3 corner = (primitive & 1u) == 0u ? uvec3(0u, 1u, 2u) : uvec3(2u, 3u, 0u);
        uvec4 a = source.words[quad + corner.x];
        bool translucent = (a.w & 0x01000000u) != 0u;
        bool water = translucent && (a.z >> 1u) == 10002u;

        vec3 vertices[3];
        rayQueryGetIntersectionTriangleVertexPositionsEXT(query, false, vertices);
        vec3 offset = rayQueryGetIntersectionObjectToWorldEXT(query, false)[3] - gridOffset;
        vec3 first = vertices[0] + offset;
        vec3 second = vertices[1] + offset;
        vec3 third = vertices[2] + offset;
        vec3 e1 = vertices[1] - vertices[0], e2 = vertices[2] - vertices[0];
        vec3 crossEdges = cross(e1, e2);
        float area = length(crossEdges);
        if (area < 1e-5 || maxOf(abs(e1)) > 1.99 || maxOf(abs(e2)) > 1.99) continue;
        vec3 normal = crossEdges / area;
        if (chunkTerrainTrack1(first, second, third, e1, e2, normal, water)) continue;

        bool multipleCells;
        uint cell = chunkCandidateCell(rayOrigin, invDir, first, second, third, normal, firstStepT, t, multipleCells);
        if (cell == CHUNK_NO_CELL) continue;

        uvec4 b = source.words[quad + corner.y];
        uvec4 c = source.words[quad + corner.z];
        vec2 bary = rayQueryGetIntersectionBarycentricsEXT(query, false);
        vec2 uv0 = unpackUnorm2x16(packUnorm2x16(decodeChunkMaterialUv(a.x, uvShrink)));
        vec2 uv1 = unpackUnorm2x16(packUnorm2x16(decodeChunkMaterialUv(b.x, uvShrink)));
        vec2 uv2 = unpackUnorm2x16(packUnorm2x16(decodeChunkMaterialUv(c.x, uvShrink)));
        vec2 uv = uv0 * (1.0 - bary.x - bary.y) + uv1 * bary.x + uv2 * bary.y;
        vec4 tex = water ? vec4(1.0) : textureLod(colortex14, uv, lod);
        if (!water && tex.a < 0.1) continue;
        vec3 meanTint = (unpackUnorm4x8(a.y) + unpackUnorm4x8(b.y) + unpackUnorm4x8(c.y)).rgb * (1.0 / 3.0);
        vec3 tint = unpackUnorm4x8(packUnorm4x8(vec4(meanTint, 0.0))).rgb;
        float emission = water ? 0.0 : float(min(15u, max((a.w >> 16u) & 255u,
                                               max((b.w >> 16u) & 255u, (c.w >> 16u) & 255u)))) * (1.0 / 15.0);
        if (passTranslucent && (water || (translucent && emission <= 0.0 && tex.a < 0.98))) {
            // The old traversal can apply a multi-cell interface in more than one cell.
            if (multipleCells) event.overflowT = min(event.overflowT, t);
            else saveChunkFilter(event, cell, t, water ? exp(-waterExtinction(tint)) : evalGlassTransmittance(tex.rgb * tint, tex.a));
            continue;
        }
        event.solidCell = cell;
        event.solidT = t;
        event.edge1 = e1;
        event.edge2 = e2;
        event.uv = uv;
        event.colorAndCoverage = vec4(tex.rgb * tint, translucent ? tex.a : 1.0);
        event.emission = emission;
        rayQueryConfirmIntersectionEXT(query);
    }
    return event;
}

#endif
