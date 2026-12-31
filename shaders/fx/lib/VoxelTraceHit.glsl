#ifndef LIB_VOXEL_TRACE_HIT_GLSL
#define LIB_VOXEL_TRACE_HIT_GLSL

#include "/fx/lib/SceneGeo.glsl"

const uint VGR_CUBE_HIT = 1u << 31u;
const uint VGR_ENTITY_HIT = 1u << 24u;

struct TraceHit {
    bool  hit;
    bool  exitedGrid;
    bool  fromTrack2;
    uint  primitive; // Track 2 pool index or Track 1 source side. PRIM_END for a miss.
    float dist;
    vec3  worldPos;
    vec3  normal;
    vec3  albedo;
    vec3  throughput;
    float roughness;
    float f0;
    float pbrEmission;
    float blockEmission;
    float coverage;
    ivec3 voxel;
    float skyLight;
    #ifdef ENTITY_REFLECTIONS_ENABLED
        float heldEmission;
    #endif
    #ifdef ENTITY_REFLECTION_HISTORY
        uint entityPose;
    #endif
};

TraceHit makeMissHit() {
    TraceHit h;
    h.hit = false;
    h.exitedGrid = false;
    h.fromTrack2 = false;
    h.primitive = PRIM_END;
    h.dist = 1e6;
    h.worldPos = vec3(0.0);
    h.normal = vec3(0.0, 1.0, 0.0);
    h.albedo = vec3(0.0);
    h.throughput = vec3(1.0);
    h.roughness = 1.0;
    h.f0 = 0.04;
    h.pbrEmission = 0.0;
    h.blockEmission = 0.0;
    h.coverage = 1.0;
    h.voxel = ivec3(-1);
    h.skyLight = 1.0;
    #ifdef ENTITY_REFLECTIONS_ENABLED
        h.heldEmission = 0.0;
    #endif
    #ifdef ENTITY_REFLECTION_HISTORY
        h.entityPose = 0u;
    #endif
    return h;
}

void readHitMaterial(inout TraceHit hit, vec2 uv, ivec2 specSize, vec3 albedoSrgb, float blockEmit, float coverage) {
    vec4 spec = fetchSceneSpecular(uv, specSize);
    hit.albedo = srgbToLinear(albedoSrgb);
    hit.roughness = 1.0 - spec.r;
    hit.f0 = spec.g;
    hit.pbrEmission = decodeLabPBREmission(spec.a);
    hit.blockEmission = blockEmit;
    hit.coverage = coverage;
}

bool isOpaqueTrack1Voxel(ivec3 voxel) { return cellIsOpaqueCube(voxel); }

vec3 voxelSafeDirection(vec3 rayDir) {
    return vec3(
        abs(rayDir.x) < 1e-6 ? (rayDir.x < 0.0 ? -1e-6 : 1e-6) : rayDir.x,
        abs(rayDir.y) < 1e-6 ? (rayDir.y < 0.0 ? -1e-6 : 1e-6) : rayDir.y,
        abs(rayDir.z) < 1e-6 ? (rayDir.z < 0.0 ? -1e-6 : 1e-6) : rayDir.z
    );
}

vec3 makeCornerSafeRayOrigin(vec3 worldPos, vec3 geoNormal, vec3 toCam, float camDist) {
    vec3 orig = worldPos + geoNormal * (0.018 + 0.001 * camDist) + toCam * (0.014 + 0.0006 * camDist);
    ivec3 vc = worldToVoxelCell(orig);
    if (isOpaqueTrack1Voxel(vc)) {
        orig = worldPos + geoNormal * 0.045 + toCam * 0.065;
        vc = worldToVoxelCell(orig);
        if (isOpaqueTrack1Voxel(vc)) {
            orig = worldPos + toCam * 0.16;
        }
    }
    return orig;
}

#ifdef ENTITY_REFLECTIONS_ENABLED
vec4 sampleEntityPatch(uint texturePatch, vec2 uv) {
    uint dims = ENTITY_META(texturePatch, 0u);
    ivec2 size = ivec2(dims & 65535u, dims >> 16u);
    ivec2 texel = clamp(ivec2(uv * vec2(size)), ivec2(0), size - 1);
    uint offset = ENTITY_META(texturePatch, 1u);
    return unpackUnorm4x8(ENTITY_TEXEL(offset + uint(texel.x + texel.y * size.x)));
}
#endif

#ifndef LUMI_VGR_RECORD_TRACE
struct VoxelHitSample {
    vec3 rawNormal;
    vec2 uv;
    vec4 tintedTexel;
    float emission;
};

TraceHit finishVoxelSurfaceHit(uint winner, uint faceIdx, ivec3 voxel, uint tintAndSky,
                               vec3 voxelOrigin, vec3 safeDir, float distance, vec3 throughput,
                               VoxelHitSample hitSample, bool includeEntities) {
    TraceHit result = makeMissHit();
    result.hit = true;
    result.voxel = voxel;
    result.throughput = throughput;
    result.dist = distance;
    result.worldPos = voxelToWorldPos(voxelOrigin + safeDir * distance);
    result.fromTrack2 = (winner & VGR_CUBE_HIT) == 0u;
    if (result.fromTrack2) {
        result.primitive = winner & PRIM_END;
        float triArea = 0.5 * length(hitSample.rawNormal);
        vec3 triN = hitSample.rawNormal / max(2.0 * triArea, 1e-6);
        result.normal = dot(triN, safeDir) > 0.0 ? -triN : triN;
        #if defined(ENTITY_REFLECTIONS_ENABLED) && defined(VOXEL_TRACE_ALLOW_ENTITIES)
            if (includeEntities && (winner & VGR_ENTITY_HIT) != 0u) {
                result.albedo = srgbToLinear(hitSample.tintedTexel.rgb);
                result.skyLight = hitSample.emission;
                result.heldEmission = (round(hitSample.tintedTexel.a * 255.0) - 1.0) / 254.0;
                #ifdef ENTITY_REFLECTION_HISTORY
                    result.entityPose = readScenePrimPose(winner & PRIM_END);
                #endif
                return result;
            }
        #endif
    } else {
        // Keep the original side for emitter lookup, independently of
        // the shading normal, which always opposes the incident ray.
        result.primitive = faceIdx;
        result.normal = faceIndexToNormal(faceIdx);
        if (dot(result.normal,safeDir) > 0.0) result.normal = -result.normal;
    }
    ivec2 specTexSize = max(textureSize(lumiSpecAtlas, 0), ivec2(1));
    readHitMaterial(result, hitSample.uv, specTexSize, hitSample.tintedTexel.rgb,
                    hitSample.emission, hitSample.tintedTexel.a);
    result.skyLight = unpackSky(tintAndSky);
    return result;
}

// Used by both immediate hits and the deferred consumer of a VGR hit record.
TraceHit resolveVoxelSurfaceHit(uint winner, uint faceIdx, ivec3 voxel, uint tintAndSky,
                               vec3 voxelOrigin, vec3 safeDir, float distance, vec3 throughput,
                               float atlasLod, vec2 invAtlasSize, bool includeEntities) {
    vec3 rawNormal = vec3(0.0);
    vec2 hitUV;
    vec4 tex;
    vec3 tint;
    float emit;
    if ((winner & VGR_CUBE_HIT) != 0u) {
        bool isTinted, isTranslucent;
        vec3 localHit = (voxelOrigin + safeDir * distance) - vec3(voxel);
        hitUV = decodeFaceAtlasUV(winner, faceIdx, localHit, invAtlasSize, tintAndSky, isTinted, isTranslucent, emit);
        tint = unpackFaceTint(tintAndSky, isTinted);
        tex = textureLod(lumiBlockAtlas, hitUV, atlasLod);
        if (!isTranslucent) tex.a = 1.0;
    } else {
        uint primitive = winner & PRIM_END;
        uvec4 packedShade = readScenePrimMaterial(primitive);
        uint material = packedShade.w;
        vec3 p0, e1, e2;
        uvec2 info = PRIM_TRAVERSAL(primitive).xy;
        uvec4 geo = PRIM_GEO(primitive);
        unpackScenePrimGeo(geo, info.x, p0, e1, e2);
        vec3 pvec = cross(safeDir, e2);
        float invDet = 1.0 / dot(e1, pvec);
        vec3 localOrigin = voxelOrigin - vec3(voxel);
        vec3 tvec = localOrigin - p0;
        float u = dot(tvec, pvec) * invDet;
        float v = dot(safeDir, cross(tvec, e1)) * invDet;
        hitUV = scenePrimHitUV(packedShade, u, v);
        rawNormal = cross(e1, e2);
        #if defined(ENTITY_REFLECTIONS_ENABLED) && defined(VOXEL_TRACE_ALLOW_ENTITIES)
            bool entity = includeEntities && (winner & VGR_ENTITY_HIT) != 0u;
            if (entity) {
                tex = sampleEntityPatch(readScenePrimTexturePatch(primitive), hitUV);
            } else
        #endif
        {
            tex = scenePrimWater(material) ? vec4(1.0) : textureLod(lumiBlockAtlas, hitUV, atlasLod);
            if (!scenePrimTranslucent(material)) tex.a = 1.0;
        }
        tint = unpackUnorm4x8(material).rgb;
        emit = unpackScenePrimEmission(material);
    }
    VoxelHitSample hitSample = VoxelHitSample(rawNormal, hitUV, vec4(tex.rgb * tint, tex.a), emit);
    return finishVoxelSurfaceHit(winner, faceIdx, voxel, tintAndSky, voxelOrigin, safeDir,
                                 distance, throughput, hitSample, includeEntities);
}
#endif

#endif
