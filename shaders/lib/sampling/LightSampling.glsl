#ifndef LIB_LUMISTRAL_SAMPLING_GLSL
#define LIB_LUMISTRAL_SAMPLING_GLSL

#include "/lib/frame/Projection.glsl"
#include "/lib/surface/GBuffer.glsl"
#include "/lib/surface/LabPBR.glsl"

#include "/lib/sampling/EmitterSampling.glsl"
#include "/lib/lighting/HitLighting.glsl"
#include "/lib/sampling/SamplingStorage.glsl"
#include "/lib/sampling/PathGuide.glsl"

// ============================================================================
// Port of Luminolith live sampling (luminolith/shaders/emitters.slang):
//  - Plan A dynamic 4-level LOD light grid (64 emitters per cell, alias table,
//    reverse hash lookup, in-cell visibility demotion)
//  - Emitter/texel sampling via Lumithos' exact emitter surface sampler
//  - Strictly unbiased bounded GGX VNDF + power-heuristic MIS (direct vs
//    continuation, and reverse MIS when a continuation ray hits an emitter)
//  - Adaptive NEE probability against daylight
// ============================================================================

// Forward light sampling and the competing BSDF hit must see the same
// surface, including cutout coverage and the material at the endpoint.
const float LUM_CONNECTION_LOD = 0.0;
const uint LUM_INVALID_EMITTER = 0xffffffffu;

float lumMisPowerWeight(float primaryPdf, float otherPdf) {
    float m = max(primaryPdf, otherPdf);
    if (m <= 1e-30) return 0.0;
    float a = primaryPdf / m;
    float b = otherPdf / m;
    return (a * a) / max(a * a + b * b, 1e-30);
}

vec3 lumSampleSunDisc(vec3 sun, vec2 u, float angularRadius) {
    float r = sqrt(u.x) * angularRadius;
    float phi = TWO_PI * u.y;
    float s = sun.z >= 0.0 ? 1.0 : -1.0;
    float a = -1.0 / (s + sun.z);
    float b = sun.x * sun.y * a;
    vec3 t = vec3(1.0 + s * sun.x * sun.x * a, s * b, -s * sun.x);
    vec3 bt = vec3(b, s + sun.y * sun.y * a, -sun.y);
    return normalize(sun + t * (r * cos(phi)) + bt * (r * sin(phi)));
}

void lumEvalPbrBrdfSplit(LumSurface s, vec3 V, vec3 N, vec3 L, float alpha, out vec3 outDiff, out vec3 outSpec) {
    float nl = dot(N, L);
    if (nl <= 0.0) { outDiff = vec3(0.0); outSpec = vec3(0.0); return; }
    float nv = max(dot(N, V), 1e-4);
    vec3 H = normalize(V + L);
    float nh = saturate(dot(N, H));
    float vh = saturate(dot(V, H));
    vec3 F = fresnelSchlick(s.f0, vh);
    float D = lumGgxD(nh, alpha);
    float vis = visSmithGGX(nv, nl, alpha);
    outSpec = F * (D * vis) * nl;
    outDiff = (1.0 - F) * ((1.0 - s.metal) * s.albedo * INV_PI) * nl;
}

float lumLuma(vec3 c) { return dot(c, vec3(0.2126, 0.7152, 0.0722)); }

// ---- Emitter table accessors (adapted from Luminolith EmitterQuad) ----
vec3 lumEmitterCenter(uint rawIdx) {
    return voxelToWorldPos(lightList.lights[rawIdx].posAndPower.xyz);
}

float lumEmitterFlux(uint rawIdx) {
    // Prepare2 stores surfaceEmission() flux; NEE emits surfaceEmission*EMISSIVE_SCALE.
    return max(lightList.lights[rawIdx].colorAndMeta.w, 0.0) * EMISSIVE_SCALE;
}

float lumEmitterWeight(uint rawIdx, vec3 cmin, vec3 cmax, vec3 faceN) {
    float flux = lumEmitterFlux(rawIdx);
    if (flux <= 0.0) return 0.0;
    vec3 p = lumEmitterCenter(rawIdx);
    vec3 cBack = vec3(
        faceN.x >= 0.0 ? cmin.x : cmax.x,
        faceN.y >= 0.0 ? cmin.y : cmax.y,
        faceN.z >= 0.0 ? cmin.z : cmax.z
    );
    float projR = dot(faceN, p - cBack);
    if (projR <= 0.0) return 0.0;
    vec3 closest = clamp(p, cmin, cmax);
    float d2Near = dot(p - closest, p - closest);
    vec3 center = 0.5 * (cmin + cmax);
    float d2Center = dot(p - center, p - center);
    float d2 = 0.7 * d2Near + 0.3 * d2Center + 0.75;
    float cosR = min(1.0, projR * inversesqrt(d2));
    return flux * cosR / d2;
}

// ---- Pending-cell keys and build-job allocation (Luminolith DrainGrid/ScanGrid) ----
void lumQueuePendingKey(uvec2 key, vec3 anchor) {
    if (lumSampling.gridControl[1] >= LUM_MAX_PENDING_KEYS) return;
    uint bh = lumHashKey(key) & (LUM_GRID_HASH_BLOOM_BITS - 1u);
    uint mask = 1u << (bh & 31u);
    uint word = bh >> 5u;
    uint prev = atomicOr(lumSampling.pendingBloom[word], mask);
    if ((prev & mask) != 0u) return;
    uint idx = atomicAdd(lumSampling.gridControl[1], 1u);
    if (idx < LUM_MAX_PENDING_KEYS) {
        lumSampling.pendingA[idx] = uvec4(key.x, key.y, floatBitsToUint(anchor.x), floatBitsToUint(anchor.y));
        lumSampling.pendingB[idx] = uvec4(floatBitsToUint(anchor.z), 0u, 0u, 0u);
    }
}

void lumEnsureKeyQueued(uvec2 key, uint frameId, uint maxBatch, uint minEvictAge, uint jobFlags, vec3 anchor) {
    uint bucket = lumHashKey(key) & (LUM_GRID_BUCKETS - 1u);
    uint base = bucket * LUM_GRID_WAYS;
    uint victimSlot = 0xffffffffu;
    uint victimState = 0u;
    bool foundEmpty = false;
    uint oldestAge = 0u;
    for (uint w = 0u; w < LUM_GRID_WAYS; ++w) {
        uint s = base + w;
        uvec4 slot = lumSampling.gridSlots[s];
        if (slot.x == key.x && slot.y == key.y && (slot.z & (LUM_READY_BIT | LUM_PENDING_BIT)) != 0u) {
            lumSampling.gridSlots[s].w = frameId;
            return;
        }
        if (slot.z == 0u) {
            if (!foundEmpty) { foundEmpty = true; victimSlot = s; victimState = 0u; }
        } else if (!foundEmpty && (slot.z & LUM_PENDING_BIT) == 0u) {
            uint age = frameId - slot.w;
            if (age > minEvictAge && (victimSlot == 0xffffffffu || age > oldestAge)) {
                oldestAge = age; victimSlot = s; victimState = slot.z;
            }
        }
    }
    if (victimSlot == 0xffffffffu) return;
    uint reserved = uint(lumSampling.gridControl[3] == frameId);
    uint limit = min(maxBatch, LUM_MAX_BUILD_BATCH - reserved);
    if (lumSampling.gridControl[2] >= limit) return;

    uint bh = lumHashKey(key) & (LUM_GRID_HASH_BLOOM_BITS - 1u);
    uint bmask = 1u << (bh & 31u);
    uint bprev = atomicOr(lumSampling.buildBloom[bh >> 5u], bmask);
    if ((bprev & bmask) != 0u) return;

    uint prev = atomicCompSwap(lumSampling.gridSlots[victimSlot].z, victimState, LUM_PENDING_BIT);
    if (prev != victimState) return;

    uint ticket = atomicAdd(lumSampling.gridControl[2], 1u);
    if (ticket >= limit) {
        lumSampling.gridSlots[victimSlot].z = victimState;
        return;
    }
    lumSampling.buildQueue[ticket] = uvec4(victimSlot, key, jobFlags);
    atomicMax(lumSampling.gridControl[0], ticket + 1u);
    lumSampling.gridSlots[victimSlot].x = key.x;
    lumSampling.gridSlots[victimSlot].y = key.y;
    lumSampling.gridSlots[victimSlot].w = frameId;
    ivec3 cell;
    uint face, lod;
    lumUnpackLodKey(key, cell, face, lod);
    lumSampling.gridAnchor[victimSlot].xyz = floatBitsToUint(anchor - lumCellMinRel(cell, lod));
}

void lumDrainPendingGrid(uint tid) {
    if (emitterCandidateCount() == 0u) return;
    uint frameId = uint(frameCounter);
    if (frameId >= 16u && (frameId & 3u) != 0u) return;
    uint count = min(lumSampling.gridControl[1], LUM_MAX_PENDING_KEYS);
    if (tid < count) {
        uvec4 pa = lumSampling.pendingA[tid];
        uvec4 pb = lumSampling.pendingB[tid];
        uvec2 key = uvec2(pa.x, pa.y);
        if ((key.y & 0x80000000u) != 0u) {
            vec3 anchor = vec3(uintBitsToFloat(pa.z), uintBitsToFloat(pa.w), uintBitsToFloat(pb.x));
            uint maxB = (frameId < 16u) ? 32u : 16u;
            maxB = min(maxB, LUM_MAX_BUILD_BATCH);
            lumEnsureKeyQueued(key, frameId + 1u, maxB, 128u, 0u, anchor);
        }
    }
}

bool lumLookupCell(vec3 p, vec3 ng, bool allowEnqueue, out uint slotIdx, out uint count,
                   out float cellIrr, out float cellSunFrac) {
    slotIdx = 0u; count = 0u; cellIrr = 0.0; cellSunFrac = 0.0;
    if (emitterCandidateCount() == 0u) return false;
    uint lod = uint(lumSelectLod(p));
    ivec3 cell = lumCellCoords(p, lod);
    uint face = voxelFaceIndex(ng, true);
    uvec2 key = lumPackLodKey(cell, face, lod);
    uint bucket = lumHashKey(key) & (LUM_GRID_BUCKETS - 1u);
    uint base = bucket * LUM_GRID_WAYS;
    // Fetch all four ways without serial early exits. Retain the first match.
    uint state = 0u;
    for (uint w = 0u; w < LUM_GRID_WAYS; ++w) {
        uvec4 entry = lumSampling.gridSlots[base + w];
        if (state == 0u && entry.xy == key && (entry.z & LUM_READY_BIT) != 0u) {
            slotIdx = base + w;
            state = entry.z;
        }
    }
    if (state != 0u) {
        count = state & 0xffu;
        cellIrr = unpackHalf2x16((state >> 8u) & 0xffffu).x;
        cellSunFrac = float((state >> 24u) & 0xfu) * (1.0 / 15.0);
        lumSampling.gridSlots[slotIdx].w = uint(frameCounter) + 1u;
        return true;
    }
    if (allowEnqueue && lod == 0u) {
        // Luminolith queues only 2m secondary cells from lookup misses; higher
        // LODs are seeded by scanPrimaryGrid from the primary surface buffer.
        lumQueuePendingKey(key, p);
    }
    return false;
}

#ifdef LUMISTRAL_SAMPLING_BUILD
#include "/lib/sampling/LightGridBuild.glsl"
#endif

void lumScanPrimaryGridPixel(ivec2 px) {
    if (emitterCandidateCount() == 0u) return;
    ivec2 res = ivec2(screenSize());
    if (any(greaterThanEqual(px, res))) return;
    if (((px.x | px.y) & 1) != 0) return;
    float depth = texelFetch(depthtex1, px, 0).r;
    if (depth >= 0.999999) return;
    vec2 uv = (vec2(px) + 0.5) * texelSize();
    vec3 viewPos = screenToView(vec3(uv, depth));
    vec3 worldPos = viewToWorld(viewPos);
    GBufferMat mat = readGBuffer(px);
    if (mat.isHand) return;
    uint lod = uint(lumSelectLod(worldPos));
    ivec3 cell = lumCellCoords(worldPos, lod);
    uvec2 key = lumPackLodKey(cell, voxelFaceIndex(mat.geoNormal, true), lod);
    lumEnsureKeyQueued(key, uint(frameCounter) + 1u, LUM_MAX_BUILD_BATCH, 0u, 1u, worldPos);
}

void lumRequestCellDirect(vec3 p, vec3 ng, uint jobFlags, vec3 anchor) {
    if (emitterCandidateCount() == 0u) return;
    uint lod = uint(lumSelectLod(p));
    ivec3 cell = lumCellCoords(p, lod);
    uvec2 key = lumPackLodKey(cell, voxelFaceIndex(ng, true), lod);
    lumEnsureKeyQueued(key, uint(frameCounter) + 1u, LUM_MAX_BUILD_BATCH, 0u, jobFlags, anchor);
}

// ---- Runtime O(1) alias sampling + reverse lookup ----
bool lumSampleO1(uint slotIdx, uint count, float u, out uint emitterIdx, out float pmf) {
    emitterIdx = LUM_INVALID_EMITTER; pmf = 0.0;
    if (count == 0u) return false;
    float scaled = u * float(count);
    uint i = min(uint(scaled), count - 1u);
    float frac = scaled - float(i);
    uvec4 s = lumSampling.pages[slotIdx].aliases[i];
    float threshold = uintBitsToFloat(s.x);
    if (frac >= threshold) s = lumSampling.pages[slotIdx].aliases[s.z];
    uint key = s.y;
    pmf = uintBitsToFloat(s.w);
    if (pmf <= 0.0) return false;
    uint raw;
    if (!lumResolveEmitterKey(key, raw)) return false;
    emitterIdx = raw;
    return true;
}

float lumLookupProb(uint slotIdx, uint emitterIdx) {
    uint emitterKey = emitterWorldKey(emitterIdx);
    for (uint probe = 0u; probe < LUM_GRID_HASH_SIZE; ++probe) {
        uint h = lumGridHashIndex(emitterKey, probe);
        uint entry = lumSampling.pages[slotIdx].reverseHash[h];
        if (entry == 0u) return 0.0;
        if ((entry >> 8u) == (emitterKey & 0x00ffffffu)) {
            uint localSlot = (entry & 255u) - 1u;
            uvec4 choice = lumSampling.pages[slotIdx].aliases[localSlot];
            if (choice.y == emitterKey) return uintBitsToFloat(choice.w);
        }
    }
    return 0.0;
}

// ---- Luminos-style emitter surface sampling (no spatial share partition) ----
bool lumSampleEmitterPoint(uint rawIdx, vec3 vPos, vec3 normal, vec2 surfaceRandom,
                           out vec3 emitRgb, out vec3 lDir, out float r2,
                           out float cosY, out float inverseAreaPdf) {
    emitRgb = vec3(0.0); lDir = vec3(0.0, 1.0, 0.0); r2 = 0.0; cosY = 0.0; inverseAreaPdf = 0.0;
    ivec3 voxel = ivec3(floor(lightList.lights[rawIdx].posAndPower.xyz));
    EmitterSample point = sampleEmitterSurface(rawIdx, voxel, vPos, surfaceRandom);
    if (point.inverseAreaPdf <= 0.0) return false;
    vec3 delta = point.position - vPos;
    r2 = dot(delta, delta);
    if (r2 <= 1e-8) return false;
    float dist = sqrt(r2);
    lDir = delta / dist;
    float NoL = dot(normal, lDir);
    float projected = dot(point.normal, -lDir);
    float emitterCosine = point.primitive != PRIM_END ? abs(projected) : projected;
    if (min(NoL, emitterCosine) <= 0.0) return false;

    vec3 albedo;
    float emission;
    if (!evaluateEmitterMaterial(point, LUM_CONNECTION_LOD, textureSize(lumiSpecAtlas, 0), albedo, emission)) return false;
    vec3 vis = traceVisibility(vPos, lDir, dist, LUM_CONNECTION_LOD, point.primitive);
    if (maxOf(vis) <= 1e-4) return false;

    emitRgb = albedo * (emission * EMISSIVE_SCALE) * vis;
    cosY = emitterCosine;
    inverseAreaPdf = point.inverseAreaPdf;
    return true;
}

float lumSunlitPNee(float cellIrr, vec3 n, vec3 sunDir, vec3 sunEnergy) {
    float envRef = lumLuma(sunEnergy) * max(0.0, dot(n, sunDir)) * 0.25 + 0.35;
    float ratio = cellIrr / max(cellIrr + envRef, 1e-5);
    return (ratio < 0.06) ? 0.0 : clamp(ratio * 2.5, 0.15, 1.0);
}

// Primary local-light NEE. One point and one visibility segment can serve
// both lobes at the same receiver. Their acceptance probabilities, BSDFs
// and competing continuation densities remain independent inputs.
struct LumConnection {
    vec3 Le;
    vec3 dir;
    float r2;
    float cosY;
    float invArea;
    float pmf;
};

float lumPrimaryProbability(vec3 x, vec3 n, vec3 V, float irr) {
    vec3 sun = getShadowLightDir();
    vec3 energy = getDirectLightColor();
    if (maxOf(energy * max(dot(n, sun), 0.0)) <= 1e-5) return 1.0;
    float whenLit = lumSunlitPNee(irr, n, sun, energy);
    if (whenLit == 1.0) return 1.0;
    return maxOf(sampleShadowFastRay(x, n, -V)) > 1e-4 ? whenLit : 1.0;
}

vec3 lumRayOrigin(vec3 x, vec3 ng) {
    return x + ng * 0.02;
}

bool lumConnectLight(vec3 x, vec3 ng, uint slot, uint count, inout uint rng, out LumConnection c) {
    uint raw;
    if (!lumSampleO1(slot, count, lumRand(rng), raw, c.pmf)) return false;
    vec2 uv = vec2(lumRand(rng), lumRand(rng));
    return lumSampleEmitterPoint(raw, worldToVoxelPos(lumRayOrigin(x, ng)), ng, uv,
                                 c.Le, c.dir, c.r2, c.cosY, c.invArea);
}

float lumLightPdf(float p, float pmf, float inverseAreaPdf, float distanceSq, float cosAtLight) {
    float qArea = (p * pmf) / max(inverseAreaPdf, 1e-20);
    return qArea * (distanceSq / max(cosAtLight, 1e-6));
}

float lumConnectionPdf(LumConnection c, float p) {
    return lumLightPdf(p, c.pmf, c.invArea, c.r2, c.cosY);
}

// A local emitter is sampled in solid angle. A directional sun has a
// distinct MIS density and selection probability, but competes against
// the same cosine/guide mixture as the other incident directions.
vec3 lumDiffuseEstimate(vec3 incident, vec3 dir, float nl, float density, float denominator,
                        uint pgSlot, uint face, uint root, float guide) {
    float pCos = nl * INV_PI;
    float cont = (guide > 0.0 && root > 0u)
        ? mix(pCos, lumPgEvalQuad8Pdf(pgSlot, face, root, dir), guide) : pCos;
    return incident * (pCos * (lumMisPowerWeight(density, cont) / denominator));
}

vec3 lumDiffuseConnection(LumConnection c, float p, vec3 n,
                          uint pgSlot, uint face, uint root, float guide) {
    float nl = dot(n, c.dir);
    if (nl <= 0.0) return vec3(0.0);
    float q = lumConnectionPdf(c, p);
    return lumDiffuseEstimate(c.Le, c.dir, nl, q, max(q, 1e-20), pgSlot, face, root, guide);
}

vec3 lumGlossyConnection(LumConnection c, float p, vec3 n, vec3 V, vec3 f0, float alpha, vec3 env) {
    float nl = dot(n, c.dir);
    if (nl <= 0.0) return vec3(0.0);
    float nv = max(dot(n, V), 1e-4);
    vec3 H = normalize(V + c.dir);
    float nh = saturate(dot(n, H));
    float vh = saturate(dot(V, H));
    vec3 F = fresnelSchlick(f0, vh);
    float D = lumGgxD(nh, alpha);
    float vis = visSmithGGX(nv, nl, alpha);
    vec3 demod = (F * (D * vis * nl)) / max(env, vec3(0.001));
    float q = lumConnectionPdf(c, p);
    float pGgx = lumPdfBoundedVNDF(nv, nh, alpha);
    return c.Le * demod * (lumMisPowerWeight(q, pGgx) / max(q, 1e-20));
}

// ---- Reverse MIS / emitter identification on traced hits ----
bool lumEmitterOfHit(TraceHit hit, out uint rawIdx) {
    rawIdx = LUM_INVALID_EMITTER;
    if (!hit.hit || hit.voxel.x < 0) return false;
    uint idx;
    if (hit.fromTrack2 && hit.primitive >= terrainPrimitiveCapacity()) return false;
    if (!findEmitter(emitterHitVoxel(hit), idx)) return false;
    // The reverse area density is already zero for any absent face,
    // omitted primitive or zero-width CDF interval. Only walk it once.
    if (lumEmitterFlux(idx) <= 0.0) return false;
    rawIdx = idx;
    return true;
}

// Fetch the face descriptor stored in the hit voxel's SurfaceVoxel.
uint hitFaceDescriptor(ivec3 voxel, uint face) {
    if (!inVoxelBounds(voxel)) return 0u;
    return readSurfaceFace(voxelLinearIndex(voxel), face);
}

// Reverse texel/area factor of sampleMaterialFace at the hit's face coordinate.
float lumMaterialFaceInversePdfAt(uint desc, vec2 st) {
    if (extendedFace(desc)) return 1.0;
    ivec2 size = lightList.atlasLayout.xy;
    ivec2 cell = lightList.atlasLayout.zw;
    ivec2 lo, hi;
    cubeEmitterBounds(desc, size, lo, hi);
    ivec2 span = hi - lo;
    if (any(lessThanEqual(span, ivec2(0)))) return 1.0;

    vec2 uv = st;
    uint xf = faceUVTransform(desc);
    if ((xf & 4u) != 0u) uv = uv.yx;
    if ((xf & 2u) != 0u) uv.x = 1.0 - uv.x;
    if ((xf & 1u) != 0u) uv.y = 1.0 - uv.y;
    vec2 px = vec2(lo) + clamp(uv, vec2(0.0), vec2(0.999999)) * vec2(span);

    bool aligned = all(equal(lo % cell, ivec2(0))) && all(equal(hi % cell, ivec2(0)));
    ivec2 a = lo, b = hi;
    float cellProbability = 1.0, cells = 1.0;
    if (aligned) {
        ivec2 start = lo / cell, end = hi / cell;
        float prior;
        float root = emitterCellMass(start, end, prior, cells);
        if (root <= 0.0) return 1.0;
        ivec2 chosen = clamp(ivec2(floor(px / vec2(cell))), start, end - ivec2(1));
        cellProbability = emitterMaterialMass(chosen, chosen + ivec2(1), prior) / root;
        a = chosen * cell;
        b = min((chosen + ivec2(1)) * cell, hi);
    }

    float prior, n;
    float total = emitterTexelMass(a, b, prior, n);
    if (total <= 0.0) return 1.0;
    ivec2 texel = clamp(ivec2(floor(px)), a, b - ivec2(1));
    float weight = prior + luma(emissiveAtlasTexel(texel).rgb);
    if (!aligned) return total / max(weight * n, 1e-20);
    float density = cellProbability * (weight / total) * cells * n;
    return 1.0 / max(density, 1e-20);
}

float lumReverseInverseAreaPdf(uint rawIdx, TraceHit hit, vec3 receiverWorld) {
    uvec4 shape = lightList.shapes[rawIdx];
    float mass = emitterHitMass(shape, hit);
    if (mass <= 0.0) return 0.0;
    if (hit.fromTrack2) {
        ScenePrim primitive = readScenePrimitive(hit.primitive);
        vec3 p0, e1, e2;
        unpackScenePrimGeo(primitive.geo, primitive.traversal.x, p0, e1, e2);
        float area = emitterPrimitiveArea(length(cross(e1, e2)), isSceneQuad(primitive.traversal.x));
        return emitterPrimitiveInversePdf(area, uintBitsToFloat(shape.z), mass);
    }
    ivec3 voxel = hit.voxel;
    uint face = hit.primitive;
    uint mask = shape.x & 63u;
    vec3 receiverLocal = worldToVoxelPos(receiverWorld) - vec3(voxel);
    if ((shape.x & EMITTER_CUBE) == 0u) {
        if (frontEmitterFaces(1u << face,receiverLocal) == 0u) return 0.0;
        return uintBitsToFloat(shape.z)/mass;
    }
    uint faces = frontEmitterFaces(mask, receiverLocal);
    if ((faces & (1u << face)) == 0u) return 0.0;
    uvec3 sides;
    vec3 w = frontFaceWeights(faces,shape.z,sides);
    float totalW = w.x + w.y + w.z;
    float invFacePick = totalW / mass;
    float invTex = 1.0;
    if ((shape.x & EMITTER_MATERIAL_BIT) != 0u) {
        vec3 T, B;
        faceBasis(face, T, B);
        vec3 normal = faceIndexToNormal(face);
        vec3 local = worldToVoxelPos(hit.worldPos) - vec3(voxel);
        vec3 rel = local - (0.5 + 0.5 * normal);
        vec2 st = vec2(dot(rel, T), dot(rel, B)) + 0.5;
        st = clamp(st, vec2(0.0), vec2(0.999999));
        invTex = lumMaterialFaceInversePdfAt(hitFaceDescriptor(voxel, face), st);
    }
    return invFacePick * invTex;
}

// The competing light density, including face selection, is defined
// at the same offset vertex as the forward light connection.
float lumReverseMisWeight(vec3 lightOrigin, TraceHit hit, float cosY, float bsdfPdf,
                          const bool sameOrigin,
                          uint slotIdx, uint gCount, float pNee) {
    if (gCount == 0u || pNee <= 0.0) return 1.0;
    uint raw;
    if (!lumEmitterOfHit(hit, raw)) return 1.0;
    float pmf = lumLookupProb(slotIdx, raw);
    if (pmf <= 0.0) return 1.0;
    float invArea = lumReverseInverseAreaPdf(raw, hit, lightOrigin);
    if (invArea <= 1e-12) return 1.0;
    float r2 = hit.dist * hit.dist;
    if (!sameOrigin) {
        // Glossy traversal may have moved the origin away from a corner.
        vec3 delta = lightOrigin - hit.worldPos;
        r2 = dot(delta, delta);
        if (r2 <= 1e-8) return 1.0;
        float projected = dot(hit.normal, delta) * inversesqrt(r2);
        cosY = hit.fromTrack2 ? abs(projected) : projected;
    }
    if (cosY <= 0.0) return 1.0;
    float qSolid = lumLightPdf(pNee, pmf, invArea, r2, cosY);
    return lumMisPowerWeight(bsdfPdf, qSolid);
}

// Full emission of an emitter hit (Luminolith-style, no spatial share suppression).
vec3 lumHitEmission(TraceHit hit) {
    float emission = surfaceEmission(hit.pbrEmission, hit.blockEmission * hit.coverage, hit.f0, hit.albedo);
    return hit.albedo * (emission * EMISSIVE_SCALE);
}

// Guide lookup helper shared by passes: deterministic per-pixel jitter so both
// NEE and continuation MIS evaluate the same guide cell.
uint lumPrimaryGuideSlot(vec3 xRel, vec3 ng, ivec2 px, int frame, bool allowAlloc,
                         out uint outFace, out uint outRoot, out float outAlpha) {
    outFace = voxelFaceIndex(ng, true);
    outRoot = 0u; outAlpha = 0.0;
    vec2 jitter = sampleBlueNoiseRG(px, frame);
    uint slot = lumPgLookupOrAllocSlot(xRel, outFace, jitter, allowAlloc);
    if (slot != 0xffffffffu) lumPgReadSlotState(slot, outRoot, outAlpha);
    return slot;
}

#endif
