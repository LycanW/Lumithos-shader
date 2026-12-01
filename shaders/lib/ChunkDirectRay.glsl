#ifndef LIB_CHUNK_DIRECT_RAY_GLSL
#define LIB_CHUNK_DIRECT_RAY_GLSL

#include "/lib/ChunkTerrainQuery.glsl"

const int MAX_TERRAIN_INTERACTIONS = 8;

#if defined(IRIS_FEATURE_RAY_QUERY_ENTITIES) && defined(ENTITY_REFLECTIONS_ENABLED) && !defined(TRACE_CHUNK_TERRAIN_ONLY)
#include "/lib/EntityRayInput.glsl"

uniform accelerationStructureEXT iris_entityScene;

TraceHit traceChunkEntity(vec3 voxelOrigin, vec3 direction, float nearT, float farT) {
    TraceHit hit = makeMissHit();
    if (entityRayInput.primitiveCount == 0u) return hit;
    rayQueryEXT query;
    rayQueryInitializeEXT(query, iris_entityScene, gl_RayFlagsNoOpaqueEXT, 1u,
                          voxelOrigin, nearT, direction, farT);
    while (rayQueryProceedEXT(query)) {
        uint index = MAX_PRIMITIVES + rayQueryGetIntersectionPrimitiveIndexEXT(query, false);
        ScenePrim material = primPool.prims[index];
        vec2 bary = rayQueryGetIntersectionBarycentricsEXT(query, false);
        vec2 uv = unpackUnorm2x16(material.uv.y) * (1.0 - bary.x - bary.y)
                + unpackUnorm2x16(material.uv.z) * bary.x
                + unpackUnorm2x16(material.uv.w) * bary.y;
        vec4 texel = sampleEntityPatch(material.meta.w, uv);
        float t = rayQueryGetIntersectionTEXT(query, false);
        if (texel.a < 0.5 / 255.0 || t >= hit.dist) continue;
        rayQueryConfirmIntersectionEXT(query);
        hit.hit = true;
        hit.dist = t;
        hit.albedo = srgbToLinear(texel.rgb * unpackUnorm4x8(material.meta.y).rgb);
        hit.skyLight = float((material.meta.y >> 24u) & 15u) * (1.0 / 15.0);
        hit.heldEmission = (round(texel.a * 255.0) - 1.0) / 254.0;
        #ifdef ENTITY_REFLECTION_HISTORY
            hit.entityPose = material.meta.z;
        #endif
    }
    if (hit.hit) {
        vec3 points[3];
        rayQueryGetIntersectionTriangleVertexPositionsEXT(query, true, points);
        vec3 normal = normalize(cross(points[1] - points[0], points[2] - points[0]));
        vec3 position = voxelOrigin + direction * hit.dist;
        hit.worldPos = voxelToWorldPos(position);
        hit.normal = dot(normal, direction) < 0.0 ? normal : -normal;
        hit.voxel = ivec3(floor(position));
        hit.fromTrack2 = true;
    }
    return hit;
}
#endif

vec3 chunkSafeDirection(vec3 direction) {
    vec3 signedEpsilon = mix(vec3(-1e-6), vec3(1e-6), greaterThanEqual(direction, vec3(0.0)));
    return mix(direction, signedEpsilon, lessThan(abs(direction), vec3(1e-6)));
}

TraceHit traceChunkTriangles(vec3 voxelOrigin, vec3 direction, float nearT, float farT,
                            float lod, bool passTranslucent, TraceHit endHit) {
    vec3 rayOrigin = voxelOrigin + chunkTerrainQueryOffset();
    vec2 atlasStep = 1.0 / vec2(max(textureSize(colortex14, 0), ivec2(1)));
    vec2 uvShrink = (1.0 / 32768.0) - atlasStep * irisChunkMaterialTable.subtexelStep;
    float queryStart = nearT;
    vec3 throughput = vec3(1.0);
    ivec3 previousTransmissionCell = ivec3(-999);

    for (int interaction = 0; interaction < MAX_TERRAIN_INTERACTIONS; ++interaction) {
        if (queryStart > farT) break;
        rayQueryEXT query;
        rayQueryInitializeEXT(query, iris_terrainScene, gl_RayFlagsOpaqueEXT, 1u,
                              rayOrigin, queryStart, direction, farT);
        while (rayQueryProceedEXT(query)) {}
        if (rayQueryGetIntersectionTypeEXT(query, true) == gl_RayQueryCommittedIntersectionNoneEXT) break;

        float distanceAlongRay = rayQueryGetIntersectionTEXT(query, true);
        queryStart = uintBitsToFloat(floatBitsToUint(distanceAlongRay) + 1u);
        if (endHit.hit && distanceAlongRay >= endHit.dist) break;
        uint instance = rayQueryGetIntersectionInstanceCustomIndexEXT(query, true);
        uint primitive = rayQueryGetIntersectionPrimitiveIndexEXT(query, true);
        uvec4 vertices[3];
        readChunkMaterialVertices(instance, primitive, vertices);
        vec2 bary = rayQueryGetIntersectionBarycentricsEXT(query, true);
        vec3 weights = vec3(1.0 - bary.x - bary.y, bary);
        vec2 uv = decodeChunkMaterialUv(vertices[0].x, uvShrink) * weights.x
                + decodeChunkMaterialUv(vertices[1].x, uvShrink) * weights.y
                + decodeChunkMaterialUv(vertices[2].x, uvShrink) * weights.z;
        bool translucent = (vertices[0].w & 0x01000000u) != 0u;
        bool water = translucent && (vertices[0].z >> 1u) == 10002u;
        vec4 texel = water ? vec4(1.0) : textureLod(colortex14, uv, lod);
        if (texel.a >= 0.1) {
            vec3 positions[3];
            rayQueryGetIntersectionTriangleVertexPositionsEXT(query, true, positions);
            vec3 faceNormal = normalize(cross(positions[1] - positions[0], positions[2] - positions[0]));
            vec3 hitPoint = voxelOrigin + direction * distanceAlongRay;
            ivec3 cell = ivec3(floor(hitPoint - faceNormal * 0.002));
            vec3 tint = unpackUnorm4x8(vertices[0].y).rgb * weights.x
                      + unpackUnorm4x8(vertices[1].y).rgb * weights.y
                      + unpackUnorm4x8(vertices[2].y).rgb * weights.z;
            uvec3 lightAndEmission = uvec3(vertices[0].w, vertices[1].w, vertices[2].w);
            uvec3 levels = (lightAndEmission >> 16u) & 255u;
            float emission = water ? 0.0 : float(min(15u, max(levels.x, max(levels.y, levels.z)))) * (1.0 / 15.0);
            if (passTranslucent && (water || (translucent && emission <= 0.0 && texel.a < 0.98))) {
                if (any(notEqual(previousTransmissionCell, cell))) {
                    throughput *= water ? exp(-waterExtinction(tint))
                                        : evalGlassTransmittance(texel.rgb * tint, texel.a);
                    previousTransmissionCell = cell;
                }
                if (maxOf(throughput) < 0.015) {
                    TraceHit absorbed = makeMissHit();
                    absorbed.throughput = vec3(0.0);
                    return absorbed;
                }
            } else {
                TraceHit hit = makeMissHit();
                hit.hit = true;
                hit.fromTrack2 = true;
                hit.dist = distanceAlongRay;
                hit.worldPos = voxelToWorldPos(hitPoint);
                hit.normal = dot(faceNormal, direction) > 0.0 ? -faceNormal : faceNormal;
                hit.voxel = cell;
                hit.throughput = throughput;
                hit.skyLight = saturate((dot(vec3((lightAndEmission >> 8u) & 255u), weights) - 8.0) * (1.0 / 232.0));
                readHitMaterial(hit, uv, max(textureSize(colortex15, 0), ivec2(1)), texel.rgb * tint,
                                emission, translucent ? texel.a : 1.0);
                return hit;
            }
        }
        if (interaction + 1 == MAX_TERRAIN_INTERACTIONS && queryStart <= farT) {
            TraceHit limited = makeMissHit();
            limited.dist = distanceAlongRay;
            limited.worldPos = voxelToWorldPos(voxelOrigin + direction * distanceAlongRay);
            limited.throughput = throughput;
            return limited;
        }
    }
    endHit.throughput *= throughput;
    return endHit;
}

#endif
