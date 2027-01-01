#ifndef LUMI_SCENE_VOXELIZATION_GLSL
#define LUMI_SCENE_VOXELIZATION_GLSL

#include "/lib/scene/SceneCoverage.glsl"
#ifdef LUMI_TERRAIN_QUADS
#include "/lib/scene/ScenePublication.glsl"
#endif

bool triangleOverlapsVoxelGrid(vec3 p0, vec3 p1, vec3 p2, out vec3 lo, out vec3 hi) {
    lo = min(p0, min(p1, p2));
    hi = max(p0, max(p1, p2));
    return all(greaterThanEqual(hi, vec3(0.0))) &&
           all(lessThan(lo, vec3(VOXEL_RES_XZ, VOXEL_RES_Y, VOXEL_RES_XZ)));
}


#ifdef LUMI_TERRAIN_QUADS
uint terrainTint(vec3 color, float sky, bool tinted, uint emission) {
    return packTintAndSky(tinted ? color : vec3(1.0), sky)
         | (uint(tinted && emission == 0u) << 28u);
}

// A diagonal and a full bounding square alone do not establish a cube
// face. Require both source triangles and all four actual corners.
bool fullFaceCorner(vec3 p, vec3 normal, uint face, out vec2 st) {
    vec2 t = faceLocalST(face, p);
    st = round(t);
    return abs(dot(p - 0.5, normal) - 0.5) < SCENE_GRID_EPS
        && all(lessThan(abs(t - st), vec2(SCENE_GRID_EPS)))
        && st == clamp(st, 0.0, 1.0);
}

bool captureFullFace(vec3 normal, bool trans, uint emission, uint tint, bool tinted) {
    if (maxOf(abs(normal)) < 0.99999) return false;
    uint f = normalToFaceIndex(normal);
    vec3 axis = faceIndexToNormal(f);
    ivec3 cell = ivec3(floor((vVoxelPos[0] + vVoxelPos[2]) * 0.5 - axis * 0.25));
    if (!inVoxelBounds(cell)) return false;
    vec3 base = vec3(cell);
    vec2 p, q, r, s;
    if (!fullFaceCorner(vVoxelPos[0] - base, axis, f, p)
     || !fullFaceCorner(vVoxelPos[1] - base, axis, f, q)
     || !fullFaceCorner(vVoxelPos[2] - base, axis, f, r)
     || !fullFaceCorner(fourthPosition - base, axis, f, s)
     || p + r != vec2(1) || q + s != vec2(1) || q == p || q == r) return false;
    if ((gl_SubgroupInvocationID & 2u) != 0u) return true;

    uint slot = voxelLinearIndex(cell);
    vec2 a = vTexCoord[0], b = vTexCoord[1], c = vTexCoord[2], d = fourthAttribute.xy;
    vec2 du = ((q.x != p.x) ? b - a : d - a) * (1.0 - 2.0 * p.x);
    vec2 dv = ((q.y != p.y) ? b - a : d - a) * (1.0 - 2.0 * p.y);
    vec2 atlas = vec2(sceneAtlasSize());
    vec2 span = max(abs(du), abs(dv)) * atlas;
    uint power = uint(clamp(round(log2(max(1.0, max(span.x, span.y)))), 0.0, 15.0));
    vec2 origin = min(min(a, b), min(c, d));
    uvec2 tile = uvec2(clamp(round(origin * 512.0), vec2(0), vec2(511)));
    bool swap = abs(du.y) > abs(du.x);
    uint xf = (uint(swap) << 2u) | (uint((swap ? dv.x : du.x) < 0.0) << 1u)
            | uint((swap ? du.y : dv.y) < 0.0);
    uint desc = packFaceDesc(tile, power, xf, tinted, trans, emission);

    vec3 colorB = (vColor[2].rgb + fourthTint + vColor[0].rgb) / 3.0;
    bool tintedB = minOf(colorB) < 0.99;
    float skyB = (vSkyLight[2] + fourthAttribute.z + vSkyLight[0]) / 3.0;
    uint emissionB = uint(round(max(fourthAttribute.w, max(sourceEmission.x, sourceEmission.z))));
    uint tintB = terrainTint(colorB, skyB, tintedB, emissionB);
    vec2 inv = 1.0 / atlas;
    if (power < 15u && emission == emissionB && tinted == tintedB && (!tinted || tint == tintB)
     && compactFaceUV(desc,p,inv) == a && compactFaceUV(desc,q,inv) == b
     && compactFaceUV(desc,r,inv) == c && compactFaceUV(desc,s,inv) == d) {
        if (publishFace(slot, f, desc, max(tint, tintB))) return true;
    }

    uint id = atomicAdd(primPool.extendedFaces, 1u);
    if (id >= FACE_RECORDS) {
        atomicOr(primPool.captureLoss, SOURCE_STAGING_FACE);
        return true;
    }
    FACE_DATA(id, 0u) = floatBitsToUint(vec4(a,b));
    FACE_DATA(id, 1u) = floatBitsToUint(vec4(c,d));
    uint src = slot | (f << 22u) | (uint(p.x) << 25u) | (uint(p.y) << 26u)
             | (emissionB << 27u) | (uint(tintedB) << 31u);
    FACE_DATA(id, 2u) = uvec4(src, desc, tint | (uint(q.y != p.y) << 29u), tintB);
    return true;
}
#endif

// Reserve one immutable original for all its spatial references. Primary
// records are private to capture until admission and list construction.
void storeOriginal(inout ScenePrim pr, uint id, uint ext, uint count,
                   vec3 a, vec3 e1, vec3 e2, vec2 u, vec2 v, vec2 w) {
    uint slot = pr.traversal.y & SOURCE_CELL;
    WIDE_DATA(ext, 0u) = floatBitsToUint(vec4(e1, e2.x));
    WIDE_DATA(ext, 1u) = floatBitsToUint(vec4(e2.yz, u));
    WIDE_DATA(ext, 2u) = floatBitsToUint(vec4(v, w));
    pr.geo = uvec4(floatBitsToUint(a), ext);
    pr.traversal.x = PRIM_SHARED | count;
    pr.material = sharedSceneMaterial(ext, id, slot, pr.material.w);
}

void voxelizeTriangle(vec3 rawMin, vec3 rawMax, bool isWater, bool isEntity, uint emissive4) {
    vec3 a = vVoxelPos[0];
    vec3 e1 = vVoxelPos[1] - a, e2 = vVoxelPos[2] - a;
    vec3 n = cross(e1, e2);
    float area2 = length(n);
    if (!(area2 > 0.0)) return;
    vec3 color = (vColor[0].rgb + vColor[1].rgb + vColor[2].rgb) / 3.0;
    float sky = (vSkyLight[0] + vSkyLight[1] + vSkyLight[2]) / 3.0;
#ifdef LUMI_TERRAIN_QUADS
    bool trans = sourceTranslucent;
    bool tinted = minOf(color) < 0.99;
    uint tint = terrainTint(color, sky, tinted, emissive4);
    #ifdef VOXEL_EMITTER_LIST
        if (!isWater) requestAtlasRegion(vTexCoord[0],vTexCoord[1],vTexCoord[2]);
    #endif
    if (!isWater && captureFullFace(n / area2, trans, emissive4, tint, tinted)) return;
#endif
    uint slot;
    uint count = sourceCoverage(a, e1, e2, slot);
    if (count == 0u) return;
    vec3 local = a - vec3(sceneCell(slot));
#ifdef CAPTURE_ENTITY_TRIANGLES
    uint source = atomicAdd(primPool.entityPrimCount, 1u);
    if (source >= MAX_ENTITY_PRIMITIVES) {
        atomicOr(primPool.captureLoss, SOURCE_STAGING_ENTITIES);
        return;
    }
    uint id = terrainPrimitiveCapacity() + source;
    vec2 uv[3];
    vec4 moment;
    bool cutout;
    if (!captureEntityTexture(area2, uv, source, moment, cutout)) {
        atomicOr(primPool.captureLoss, SOURCE_STAGING_PATCH);
        PRIM_TRAVERSAL(id).y = SOURCE_INVALID;
        return;
    }
    #ifdef SHADOW_ENTITY_PROGRAM
        if (moment.w > 0.0) stageHeldLight(source, moment);
    #endif
    ScenePrim pr = packScenePrim(local, e1, e2, uv[0], uv[1], uv[2], color,
                                uint(round(saturate(sky) * 15.0)), false, false, slot);
    if (cutout) pr.material.w |= 1u << PRIM_CUTOUT_BIT;
    pr.traversal.z = 0u;
    #ifdef ENTITY_REFLECTION_HISTORY
        pr.traversal.z = entityTrianglePose(a, vVoxelPos[1], vVoxelPos[2]);
    #endif
    if (count > 1u) pr.traversal.w = atomicAdd(primPool.entityExtra, count - 1u);
    storeOriginal(pr, id, WIDE_RECORDS + source, count, a, e1, e2, uv[0], uv[1], uv[2]);
    writeScenePrimitive(id, pr);
#endif
#ifdef LUMI_TERRAIN_QUADS
    // Quantize vertices on the capture lattice before differencing. The
    // same corner reconstructed by two model-view operations may differ by
    // a few ULPs. Keep tiny faces exact if rounding would rotate the plane.
    vec3 base = vec3(sceneCell(slot));
    vec3 q0 = sceneSnorm(local);
    vec3 q1 = sceneSnorm(vVoxelPos[1] - base) - q0;
    vec3 q2 = sceneSnorm(vVoxelPos[2] - base) - q0;
    vec3 qn = cross(q1,q2);
    float agreement = dot(qn,n);
    bool wide = count != 1u || !directTerrainUV(vTexCoord[0]) || !directTerrainUV(vTexCoord[1])
             || !directTerrainUV(vTexCoord[2])
             || max(maxOf(abs(q0)),max(maxOf(abs(q1)),maxOf(abs(q2)))) >= 32768.0
             || !(agreement > 0.0 && agreement*agreement >= 0.99995 * dot(n,n)*dot(qn,qn));
    uint lane = gl_SubgroupInvocationID;
    uint other = lane ^ 2u;
    uvec4 live = subgroupBallot(true);
    bool paired = subgroupBallotBitExtract(live, other);
    uint peer = paired ? other : lane;
    uvec4 peerData = subgroupShuffle(uvec4(slot, tint, emissive4, uint(wide)), peer);
    bool mergeable = paired && !wide && peerData == uvec4(slot, tint, emissive4, 0u)
                  && q0 - sceneSnorm(fourthPosition - base) == q1 - q2
                  && vTexCoord[0] + vTexCoord[2] == vTexCoord[1] + fourthAttribute.xy
                  && dot(q1, q2 - q1) == 0.0;
    uint peerCanMerge = subgroupShuffle(uint(mergeable), peer);
    bool merged = mergeable && peerCanMerge != 0u;
    bool second = paired && (lane & 2u) != 0u;
    uint size = paired && !merged ? 2u : 1u;
    uint nWide = uint(wide) + (paired ? peerData.w : 0u);
    uint first = 0u, original = 0u;
    if (!second) {
        // Reserve the backing data for the whole face before claiming any
        // primary slots. A failed wide reservation must leave no holes.
        if (nWide != 0u) original = atomicAdd(primPool.wideSources, nWide);
        if (original + nWide <= WIDE_RECORDS) {
            first = atomicAdd(primPool.primCount, size);
        } else if (original <= WIDE_RECORDS) {
            // Only the first failed reservation crosses this boundary.
            // A pair can leave one unused record at the end of the pool.
            primPool.admitted.w = original;
            atomicOr(primPool.captureLoss, SOURCE_STAGING_WIDE);
        }
    }
    uvec2 pair = subgroupShuffle(uvec2(first,original), second ? peer : lane);
    if ((second && merged) || pair.y + nWide > WIDE_RECORDS) return;
    uint id = pair.x + uint(second);
    uint limit = terrainPrimitiveCapacity();
    if (pair.x + size > limit) {
        if (id < limit) PRIM_TRAVERSAL(id).y = SOURCE_INVALID;
        atomicOr(primPool.captureLoss, SOURCE_STAGING_TERRAIN);
        return;
    }
    uint type = size == 1u ? 0u : (second ? SOURCE_SECOND : SOURCE_PAIR);
    ScenePrim pr = packScenePrim(q0 / 16384.0, q1 / 16384.0, q2 / 16384.0, vTexCoord[0], vTexCoord[1], vTexCoord[2],
                                color, emissive4, trans, isWater, slot | type);
    pr.traversal.z = tint;
    if (count > 1u) pr.traversal.w = atomicAdd(primPool.terrainExtra, count - 1u);
    if (merged) pr.traversal.x |= PRIM_QUAD;
    if (wide) storeOriginal(pr, id, pair.y + (second ? peerData.w : 0u), count,
                            a, e1, e2, vTexCoord[0], vTexCoord[1], vTexCoord[2]);
    if (second) pr.traversal.x |= PRIM_SECOND_HALF;
    writeScenePrimitive(id, pr);
#endif
}

#endif
