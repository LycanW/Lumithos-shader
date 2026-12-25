#ifndef LIB_LUMISTRAL_SAMPLING_GLSL
#define LIB_LUMISTRAL_SAMPLING_GLSL

#include "/lib/EmitterSampling.glsl"
#include "/lib/HitLighting.glsl"
#include "/lib/LumistralSamplingStorage.glsl"
#include "/lib/LumistralGuide.glsl"

// ============================================================================
// Port of Luminolith live sampling (luminolith/shaders/emitters.slang):
//  - Plan A dynamic 4-level LOD light grid (64 emitters per cell, alias table,
//    reverse hash lookup, in-cell visibility demotion)
//  - Emitter/texel sampling via Lumithos' exact emitter surface sampler
//  - Strictly unbiased bounded GGX VNDF + power-heuristic MIS (direct vs
//    continuation, and reverse MIS when a continuation ray hits an emitter)
//  - Adaptive NEE probability against daylight
// ============================================================================

const uint LUM_INVALID_EMITTER = 0xffffffffu;

#ifdef LUMISTRAL_SAMPLING_BUILD
shared uint  lumCandIds[128];
shared float lumCandW[128];
shared uint  lumHashScratch[128];
shared float lumVoseScaled[64];
shared float lumVoseProbs[64];
shared float lumVoseThresh[64];
shared uint  lumVosePartner[64];
shared uint  lumSmallStack[64];
shared uint  lumLargeStack[64];
shared float lumCellTotal;
shared uint  lumCellSunHits;
shared float lumMinThreshold;
shared uint  lumCandCount;
shared vec3  lumVisProbes[4];
#endif


float lumGgxD(float nh, float a) {
    float a2 = a * a;
    float d = (nh * nh) * (a2 - 1.0) + 1.0;
    return a2 / max(PI * d * d, 1e-12);
}

float lumPdfBoundedVNDF(float nv, float nh, float a) {
    float a2 = a * a;
    float tV = sqrt(nv * nv * (1.0 - a2) + a2);
    float k = boundedVNDF_k(nv, a);
    return lumGgxD(nh, a) / max(2.0 * (k * nv + tV), 1e-7);
}

void lumBuildBasis(vec3 n, out vec3 t, out vec3 bt) {
    float s = n.z >= 0.0 ? 1.0 : -1.0;
    float a = -1.0 / (s + n.z);
    float b = n.x * n.y * a;
    t = vec3(1.0 + s * n.x * n.x * a, s * b, -s * n.x);
    bt = vec3(b, s + n.y * n.y * a, -n.y);
}

// Strictly unbiased bounded VNDF (Dupuy & Benyoub 2023, no Cauchy tail cap).
vec3 lumSampleUnbiasedBoundedVNDF(vec3 V, vec3 N, float a, vec2 u) {
    vec3 t, bt;
    lumBuildBasis(N, t, bt);
    vec3 Ve = vec3(dot(V, t), dot(V, bt), max(dot(V, N), 1e-4));
    vec3 Vh = normalize(vec3(a * Ve.x, a * Ve.y, Ve.z));
    float k = boundedVNDF_k(Ve.z, a);
    float b = k * Vh.z;
    float phi = TWO_PI * u.y;
    float z = (1.0 - u.x) * (1.0 + b) - b;
    float sinT = sqrt(saturate(1.0 - z * z));
    vec3 Nh = vec3(sinT * cos(phi), sinT * sin(phi), z) + Vh;
    vec3 Ne = normalize(vec3(a * Nh.x, a * Nh.y, max(Nh.z, 0.0)));
    vec3 H = normalize(t * Ne.x + bt * Ne.y + N * Ne.z);
    return reflect(-V, H);
}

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

// Stable 23-bit emitter voxel key stored in alias/hash tables. Resolving it via
// findEmitter each sample keeps grid cells valid if the per-frame light list
// changes ordering after scene edits.
uint lumEncodeEmitterKey(uint rawIdx) {
    ivec3 v = ivec3(floor(lightList.lights[rawIdx].posAndPower.xyz));
    return (uint(v.x) & 255u) | ((uint(v.y) & 127u) << 8u) | ((uint(v.z) & 255u) << 15u);
}

bool lumResolveEmitterKey(uint key, out uint rawIdx) {
    ivec3 v = ivec3(int(key & 255u), int((key >> 8u) & 127u), int((key >> 15u) & 255u));
    return inVoxelBounds(v) && findEmitter(v, rawIdx);
}

float lumEmitterWeight(uint rawIdx, vec3 cmin, vec3 cmax, vec3 faceN) {
    float flux = lumEmitterFlux(rawIdx);
    if (flux <= 1e-7) return 0.0;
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
            bool hasAnchor = anchor.x != 0.0 || anchor.y != 0.0 || anchor.z != 0.0;
            if (jobFlags != 0u || (hasAnchor && lumSampling.gridAnchor[s].w == 0u))
                lumSampling.gridAnchor[s] = uvec4(floatBitsToUint(anchor), (jobFlags != 0u || hasAnchor) ? 1u : 0u);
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
    if (lumSampling.gridControl[2] >= maxBatch) return;

    uint bh = lumHashKey(key) & (LUM_GRID_HASH_BLOOM_BITS - 1u);
    uint bmask = 1u << (bh & 31u);
    uint bprev = atomicOr(lumSampling.pendingBloom[bh >> 5u], bmask);
    if ((bprev & bmask) != 0u) return;

    uint prev = atomicCompSwap(lumSampling.gridSlots[victimSlot].z, victimState, LUM_PENDING_BIT);
    if (prev != victimState) return;

    uint ticket = atomicAdd(lumSampling.gridControl[2], 1u);
    if (ticket >= maxBatch) {
        lumSampling.gridSlots[victimSlot] = uvec4(0u);
        return;
    }
    lumSampling.gridSlots[victimSlot].x = key.x;
    lumSampling.gridSlots[victimSlot].y = key.y;
    lumSampling.gridSlots[victimSlot].w = frameId;
    bool hasAnchor = anchor.x != 0.0 || anchor.y != 0.0 || anchor.z != 0.0;
    lumSampling.gridAnchor[victimSlot] = uvec4(floatBitsToUint(anchor), (jobFlags != 0u || hasAnchor) ? 1u : 0u);
    lumSampling.buildQueue[ticket] = uvec4(victimSlot, key.x, key.y, jobFlags);
    atomicMax(lumSampling.gridControl[0], ticket + 1u);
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
    uint face = lumNormalToFace(ng);
    uvec2 key = lumPackLodKey(cell, face, lod);
    uint bucket = lumHashKey(key) & (LUM_GRID_BUCKETS - 1u);
    uint base = bucket * LUM_GRID_WAYS;
    for (uint w = 0u; w < LUM_GRID_WAYS; ++w) {
        uvec4 s = lumSampling.gridSlots[base + w];
        if (s.x == key.x && s.y == key.y && (s.z & LUM_READY_BIT) != 0u) {
            slotIdx = base + w;
            count = s.z & 0xffu;
            cellIrr = unpackHalf2x16((s.z >> 8u) & 0xffffu).x;
            cellSunFrac = float((s.z >> 24u) & 0xfu) * (1.0 / 15.0);
            lumSampling.gridSlots[slotIdx].w = uint(frameCounter) + 1u;
            return true;
        }
    }
    if (allowEnqueue && lod == 0u) {
        // Luminolith queues only 2m secondary cells from lookup misses; higher
        // LODs are seeded by scanPrimaryGrid from the primary surface buffer.
        lumQueuePendingKey(key, p);
    }
    return false;
}

// ---- Alias-table build (one workgroup = one 2m..16m cell; Luminolith buildGridCells) ----
#ifdef LUMISTRAL_SAMPLING_BUILD
void lumSortCand128Desc(uint lane) {
    for (uint k = 2u; k <= 128u; k <<= 1u) {
        for (uint j = k >> 1u; j > 0u; j >>= 1u) {
            uint i = ((lane & ~(j - 1u)) << 1u) | (lane & (j - 1u));
            uint ixj = i | j;
            bool asc = (i & k) != 0u;
            float wi = lumCandW[i];
            float wj = lumCandW[ixj];
            uint idi = lumCandIds[i];
            uint idj = lumCandIds[ixj];
            bool swapIt = asc ? (wi > wj) : (wi < wj);
            if (swapIt) {
                lumCandW[i] = wj;     lumCandW[ixj] = wi;
                lumCandIds[i] = idj;  lumCandIds[ixj] = idi;
            }
            barrier();
        }
    }
}

void lumBuildGridCell(uint jobIndex) {
    uint lane = gl_LocalInvocationIndex;
    uint jobCount = min(lumSampling.gridControl[0], LUM_MAX_BUILD_BATCH);
    if (jobIndex >= jobCount) return;
    if (emitterCandidateCount() == 0u) return;

    uvec4 job = lumSampling.buildQueue[jobIndex];
    uint slotIdx = job.x;
    uvec2 key = uvec2(job.y, job.z);
    uint flags = job.w;
    uvec4 anchorBits = lumSampling.gridAnchor[slotIdx];
    vec3 anchor = vec3(uintBitsToFloat(anchorBits.x), uintBitsToFloat(anchorBits.y), uintBitsToFloat(anchorBits.z));
    bool hasAnchor = anchorBits.w != 0u;

    ivec3 cell;
    uint face, lod;
    lumUnpackLodKey(key, cell, face, lod);
    float cSize = lumCellSize(lod);
    vec3 cmin = lumCellMinRel(cell, lod);
    vec3 cmax = cmin + cSize;
    vec3 faceN = lumFaceToNormal(face);

    for (uint i = lane; i < 128u; i += 64u) {
        lumCandIds[i] = 0u;
        lumCandW[i] = -1.0;
        lumHashScratch[i] = 0u;
    }
    if (lane == 0u) {
        lumCandCount = 0u;
        lumCellTotal = 0.0;
        lumCellSunHits = 0u;
        lumMinThreshold = 0.0;
    }
    barrier();

    bool isPrimJob = (flags & 1u) != 0u;
    uint nVisProbes = (lod <= 1u && isPrimJob) ? 4u : ((lod == 0u && hasAnchor) ? 1u : 0u);
    float rayLim = 128.0;
    if (nVisProbes > 0u && lane < nVisProbes) {
        const float kFaceDepths[4] = float[4](0.18, 0.44, 0.70, 0.92);
        const vec2 kTangUV[4] = vec2[4](vec2(0.50, 0.50), vec2(0.22, 0.25), vec2(0.78, 0.30), vec2(0.48, 0.78));
        vec3 T, B, N;
        lumFaceBasis(face, T, B, N);
        if (hasAnchor) {
            vec3 anchorStart = anchor + faceN * 0.04;
            if (lane == 0u) {
                lumVisProbes[0] = anchorStart;
            } else {
                vec2 uv = kTangUV[lane];
                vec3 tangPos = cmin + (T * uv.x + B * uv.y) * cSize;
                vec3 candStart = mix(tangPos, anchor, abs(faceN)) + faceN * 0.04;
                vec3 seg = candStart - anchorStart;
                float segLen = length(seg);
                if (segLen > 1e-4) {
                    vec3 segDir = seg / segLen;
                    TraceHit wallHit = traceScene(anchorStart, segDir, 0.0, false);
                    lumVisProbes[lane] = (wallHit.hit && wallHit.dist < segLen)
                        ? (anchorStart + segDir * max(wallHit.dist - 0.05, 0.0))
                        : candStart;
                } else {
                    lumVisProbes[lane] = anchorStart;
                }
            }
        } else {
            vec2 uv = kTangUV[lane];
            float uN = (dot(faceN, vec3(1.0)) > 0.0) ? kFaceDepths[lane] : (1.0 - kFaceDepths[lane]);
            vec3 u3 = T * uv.x + B * uv.y + abs(faceN) * uN;
            lumVisProbes[lane] = cmin + u3 * cSize + faceN * 0.04;
        }
    }
    barrier();

    uint lightCount = emitterCandidateCount();
    for (uint baseLight = 0u; baseLight < lightCount; baseLight += 64u) {
        uint raw = baseLight + lane;
        if (raw < lightCount && lumEmitterFlux(raw) > 1e-7) {
            float w = lumEmitterWeight(raw, cmin, cmax, faceN);
            if (w > lumMinThreshold) {
                if (nVisProbes > 0u) {
                    uint visHits = 0u;
                    vec3 pEnd = lumEmitterCenter(raw);
                    for (uint pr = 0u; pr < nVisProbes; ++pr) {
                        vec3 delta = pEnd - lumVisProbes[pr];
                        float d2 = dot(delta, delta);
                        if (d2 <= 1e-4) {
                            visHits += 1u;
                        } else {
                            float dist = sqrt(d2);
                            if (dist <= rayLim) {
                                vec3 dir = delta / dist;
                                if (dot(faceN, dir) > -0.05) {
                                    TraceHit wh = traceScene(lumVisProbes[pr], dir, 0.0, false);
                                    if (!wh.hit || wh.dist >= max(dist - 0.12, 0.01)) visHits += 1u;
                                }
                            }
                        }
                    }
                    w *= (nVisProbes == 1u)
                        ? ((visHits > 0u) ? 1.0 : 0.04)
                        : ((float(visHits) + 0.16) / 4.16);
                }
                if (w > lumMinThreshold) {
                    uint pos = atomicAdd(lumCandCount, 1u);
                    if (pos < 128u) {
                        lumCandIds[pos] = raw;
                        lumCandW[pos] = w;
                    }
                }
            }
        }
        barrier();
        if (lumCandCount > LUM_GRID_K) {
            lumSortCand128Desc(lane);
            if (lane == 0u) {
                lumCandCount = LUM_GRID_K;
                if (lumCandW[LUM_GRID_K - 1u] > 0.0) lumMinThreshold = lumCandW[LUM_GRID_K - 1u];
            }
            lumCandW[lane] = lane < LUM_GRID_K ? lumCandW[lane] : -1.0;
            lumCandW[lane + 64u] = -1.0;
            barrier();
        }
    }

    lumSortCand128Desc(lane);
    uint finalN = min(lumCandCount, LUM_GRID_K);
    if (lane == 0u) {
        float total = 0.0;
        for (uint i = 0u; i < finalN; ++i) {
            if (lumCandW[i] > 0.0) total += lumCandW[i];
            else { finalN = i; break; }
        }
        if (total > 0.0 && finalN > 0u) {
            uint sTop = 0u, lTop = 0u;
            for (uint i = 0u; i < finalN; ++i) {
                float p = lumCandW[i] / total;
                lumVoseProbs[i] = p;
                float sc = p * float(finalN);
                lumVoseScaled[i] = sc;
                lumVoseThresh[i] = 1.0;
                lumVosePartner[i] = i;
                if (sc < 1.0) lumSmallStack[sTop++] = i;
                else lumLargeStack[lTop++] = i;
            }
            while (sTop > 0u && lTop > 0u) {
                uint s = lumSmallStack[--sTop];
                uint l = lumLargeStack[--lTop];
                lumVoseThresh[s] = saturate(lumVoseScaled[s]);
                lumVosePartner[s] = l;
                lumVoseScaled[l] = (lumVoseScaled[l] + lumVoseScaled[s]) - 1.0;
                if (lumVoseScaled[l] < 1.0) lumSmallStack[sTop++] = l;
                else lumLargeStack[lTop++] = l;
            }
            for (uint i = 0u; i < finalN; ++i) {
                uint eid = lumEncodeEmitterKey(lumCandIds[i]);
                uint h = ((eid * 2654435761u) >> 25u) & (LUM_GRID_HASH_SIZE - 1u);
                for (uint probe = 0u; probe < LUM_GRID_HASH_SIZE; ++probe) {
                    if (lumHashScratch[h] == 0u) {
                        lumHashScratch[h] = (eid << 8u) | (i + 1u);
                        break;
                    }
                    h = (h + 1u) & (LUM_GRID_HASH_SIZE - 1u);
                }
            }
        } else {
            finalN = 0u;
        }
        lumCandCount = finalN;
        lumCellTotal = total;
    }
    barrier();

    uint nOut = lumCandCount;
    uint aliasBase = slotIdx * LUM_GRID_K;
    if (lane < LUM_GRID_K) {
        if (lane < nOut) {
            uint aSlot = lumVosePartner[lane];
            uint aEid = lumEncodeEmitterKey(lumCandIds[aSlot]);
            lumSampling.gridAlias[aliasBase + lane] = uvec4(
                floatBitsToUint(lumVoseThresh[lane]),
                lumEncodeEmitterKey(lumCandIds[lane]),
                (aSlot << 24u) | (aEid & 0x00ffffffu),
                floatBitsToUint(lumVoseProbs[lane])
            );
        } else {
            lumSampling.gridAlias[aliasBase + lane] = uvec4(0u);
        }
    }
    uint hashBase = slotIdx * LUM_GRID_HASH_SIZE;
    lumSampling.gridHash[hashBase + lane] = lumHashScratch[lane];
    lumSampling.gridHash[hashBase + lane + 64u] = lumHashScratch[lane + 64u];

    uint nSunProbes = isPrimJob ? 15u : 8u;
    if (lane < nSunProbes) {
        vec3 sunDir = getShadowLightDir();
        vec3 sunEnergy = getDirectLightColor();
        if (maxOf(sunEnergy) > 1e-5 && dot(faceN, sunDir) > 0.0) {
            vec3 u3 = fract(vec3(float(lane + 1u) * 0.75487766, float(lane + 1u) * 0.56984029, float(lane + 1u) * 0.43015971));
            vec3 probe = mix(cmin, cmax, u3) + faceN * 0.05;
            TraceHit sh = traceScene(probe, sunDir, 0.0, false);
            if (!sh.hit || sh.dist >= rayLim) atomicAdd(lumCellSunHits, isPrimJob ? 1u : 2u);
        }
    }
    barrier();
    if (lane == 0u) {
        uint irr16 = packHalf2x16(vec2(min(lumCellTotal, 65000.0), 0.0)) & 0xffffu;
        uint sun4 = min(lumCellSunHits, 15u);
        lumSampling.gridSlots[slotIdx].z = LUM_READY_BIT | (sun4 << 24u) | (irr16 << 8u) | nOut;
    }
    barrier();
}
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
    uvec2 key = lumPackLodKey(cell, lumNormalToFace(mat.geoNormal), lod);
    lumEnsureKeyQueued(key, uint(frameCounter) + 1u, LUM_MAX_BUILD_BATCH, 0u, 1u, worldPos);
}

void lumRequestCellDirect(vec3 p, vec3 ng, uint jobFlags, vec3 anchor) {
    if (emitterCandidateCount() == 0u) return;
    uint lod = uint(lumSelectLod(p));
    ivec3 cell = lumCellCoords(p, lod);
    uvec2 key = lumPackLodKey(cell, lumNormalToFace(ng), lod);
    lumEnsureKeyQueued(key, uint(frameCounter) + 1u, LUM_MAX_BUILD_BATCH, 0u, jobFlags, anchor);
}

// ---- Runtime O(1) alias sampling + reverse lookup ----
bool lumSampleO1(uint slotIdx, uint count, float u, out uint emitterIdx, out float pmf) {
    emitterIdx = LUM_INVALID_EMITTER; pmf = 0.0;
    if (count == 0u) return false;
    float scaled = u * float(count);
    uint i = min(uint(scaled), count - 1u);
    float frac = scaled - float(i);
    uint base = slotIdx * LUM_GRID_K;
    uvec4 s = lumSampling.gridAlias[base + i];
    float threshold = uintBitsToFloat(s.x);
    uint key;
    if (frac < threshold) {
        key = s.y;
        pmf = uintBitsToFloat(s.w);
    } else {
        uint aSlot = s.z >> 24u;
        key = s.z & 0x00ffffffu;
        pmf = uintBitsToFloat(lumSampling.gridAlias[base + aSlot].w);
    }
    if (pmf <= 0.0) return false;
    uint raw;
    if (!lumResolveEmitterKey(key, raw)) {
        // Emitter no longer exists at the cached voxel: invalidate the cell so
        // a later frame rebuilds it instead of keeping dead probability mass.
        lumSampling.gridSlots[slotIdx].z = 0u;
        return false;
    }
    emitterIdx = raw;
    return true;
}

float lumLookupProb(uint slotIdx, uint emitterIdx) {
    uint emitterKey = lumEncodeEmitterKey(emitterIdx);
    uint base = slotIdx * LUM_GRID_HASH_SIZE;
    uint h = ((emitterKey * 2654435761u) >> 25u) & (LUM_GRID_HASH_SIZE - 1u);
    for (uint probe = 0u; probe < 32u; ++probe) {
        uint entry = lumSampling.gridHash[base + h];
        if (entry == 0u) return 0.0;
        if ((entry >> 8u) == emitterKey) {
            uint localSlot = (entry & 255u) - 1u;
            return uintBitsToFloat(lumSampling.gridAlias[slotIdx * LUM_GRID_K + localSlot].w);
        }
        h = (h + 1u) & (LUM_GRID_HASH_SIZE - 1u);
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
    float emitterCosine = point.triangle ? abs(projected) : projected;
    if (min(NoL, emitterCosine) <= 0.0) return false;

    vec3 albedo;
    float emission;
    if (!evaluateEmitterMaterial(point, textureSize(colortex15, 0), albedo, emission)) return false;
    vec3 vis = traceVisibility(vPos, lDir, dist);
    if (maxOf(vis) <= 1e-4) return false;

    emitRgb = albedo * (emission * EMISSIVE_SCALE) * vis;
    cosY = emitterCosine;
    inverseAreaPdf = point.inverseAreaPdf;
    return true;
}

float lumAdaptivePNee(float cellIrr, bool sunLit, vec3 n, vec3 sunDir, vec3 sunEnergy) {
    if (!sunLit || maxOf(sunEnergy) <= 1e-5) return 1.0;
    float envRef = lumLuma(sunEnergy) * max(0.0, dot(n, sunDir)) * 0.25 + 0.35;
    float ratio = cellIrr / max(cellIrr + envRef, 1e-5);
    return (ratio < 0.06) ? 0.0 : clamp(ratio * 2.5, 0.15, 1.0);
}

// Returns diffuse local-light contribution in Lumithos' irradiance/pi convention.
// outNeeRecord carries (pNee, qSolid, rawIdx) for reverse MIS when a continuation
// ray hits the same emitter; caller stores it for the next vertex.
vec3 lumSampleDiffuseNee(vec3 xRel, vec3 vPos, vec3 ng, vec3 n,
                         uint slotIdx, uint gCount, float pNee,
                         uint pgSlot, uint pgFace, uint pgRoot, float pgAlpha,
                         inout uint rng, out float outPNee, out float outQSolid, out uint outEmitter) {
    outPNee = 0.0; outQSolid = 0.0; outEmitter = LUM_INVALID_EMITTER;
    if (gCount == 0u || pNee <= 0.0) return vec3(0.0);
    if (lumRand(rng) >= pNee) return vec3(0.0);
    uint raw; float pmf;
    if (!lumSampleO1(slotIdx, gCount, lumRand(rng), raw, pmf)) return vec3(0.0);
    vec3 emitRgb, lDir; float r2, cosY, invAreaPdf;
    vec2 uSurf = vec2(lumRand(rng), lumRand(rng));
    if (!lumSampleEmitterPoint(raw, vPos, n, uSurf, emitRgb, lDir, r2, cosY, invAreaPdf)) return vec3(0.0);
    float cosX = dot(n, lDir);
    if (cosX <= 0.0 || dot(ng, lDir) <= 0.0) return vec3(0.0);
    float qArea = (pNee * pmf) / max(invAreaPdf, 1e-20);
    float qSolid = qArea * (r2 / max(cosY, 1e-6));
    float pCos = cosX * INV_PI;
    float pCont = (pgAlpha > 0.0 && pgRoot > 0u)
        ? mix(pCos, lumPgEvalQuad8Pdf(pgSlot, pgFace, pgRoot, lDir), pgAlpha)
        : pCos;
    float misW = lumMisPowerWeight(qSolid, pCont);
    outPNee = pNee;
    outQSolid = qSolid;
    outEmitter = raw;
    return emitRgb * ((cosX * INV_PI) * (misW / max(qSolid, 1e-20)));
}

// Glossy local-light NEE in demodulated units (matches Luminolith lgSampleGlossyNee).
vec3 lumSampleGlossyNee(vec3 xRel, vec3 vPos, vec3 ng, vec3 n, vec3 V,
                        vec3 f0, float alpha, vec3 env,
                        uint slotIdx, uint gCount, float pNee,
                        uint pgSlot, uint pgFace, uint pgRoot, float pgSpecAlpha,
                        inout uint rng, out float outDist, out float outPNee,
                        out float outQSolid, out uint outEmitter) {
    outDist = 65504.0; outPNee = 0.0; outQSolid = 0.0; outEmitter = LUM_INVALID_EMITTER;
    if (gCount == 0u || pNee <= 0.0) return vec3(0.0);
    if (lumRand(rng) >= pNee) return vec3(0.0);
    uint raw; float pmf;
    if (!lumSampleO1(slotIdx, gCount, lumRand(rng), raw, pmf)) return vec3(0.0);
    vec3 emitRgb, lDir; float r2, cosY, invAreaPdf;
    vec2 uSurf = vec2(lumRand(rng), lumRand(rng));
    if (!lumSampleEmitterPoint(raw, vPos, n, uSurf, emitRgb, lDir, r2, cosY, invAreaPdf)) return vec3(0.0);
    float nl = dot(n, lDir);
    if (nl <= 0.0 || dot(ng, lDir) <= 0.0) return vec3(0.0);
    float nv = max(dot(n, V), 1e-4);
    vec3 H = normalize(V + lDir);
    float nh = saturate(dot(n, H));
    float vh = saturate(dot(V, H));
    vec3 F = fresnelSchlick(f0, vh);
    float D = lumGgxD(nh, alpha);
    float vis = visSmithGGX(nv, nl, alpha);
    vec3 demod = (F * (D * vis * nl)) / max(env, vec3(0.001));
    float qArea = (pNee * pmf) / max(invAreaPdf, 1e-20);
    float qSolid = qArea * (r2 / max(cosY, 1e-6));
    float pGgx = lumPdfBoundedVNDF(nv, nh, alpha);
    float pCont = (pgSpecAlpha > 0.0 && pgRoot > 0u)
        ? mix(pGgx, lumPgEvalQuad8Pdf(pgSlot, pgFace, pgRoot, lDir), pgSpecAlpha)
        : pGgx;
    float misW = lumMisPowerWeight(qSolid, pCont);
    outDist = sqrt(r2);
    outPNee = pNee;
    outQSolid = qSolid;
    outEmitter = raw;
    return emitRgb * (demod * (misW / max(qSolid, 1e-20)));
}

// ---- Reverse MIS / emitter identification on traced hits ----
bool lumEmitterOfHit(TraceHit hit, out uint rawIdx) {
    rawIdx = LUM_INVALID_EMITTER;
    if (!hit.hit || hit.voxel.x < 0) return false;
    uint idx;
    if (!findEmitter(hit.voxel, idx)) return false;
    uvec4 shape = lightList.shapes[idx];
    if ((shape.x & 0x00ffffffu) == 0u) return false;
    if (lumEmitterFlux(idx) <= 1e-5) return false;
    if ((shape.x & EMITTER_CUBE) != 0u) {
        uint face = normalToFaceIndex(hit.normal);
        if ((shape.x & (1u << face)) == 0u) return false;
    } else {
        if (hit.fromTrack2 && !emitterIncludesPrimitive(shape, hit.primitive)) return false;
    }
    rawIdx = idx;
    return true;
}

// Fetch the face descriptor stored in the hit voxel's SurfaceVoxel.
uint hitFaceDescriptor(ivec3 voxel, uint face) {
    if (!inVoxelBounds(voxel)) return 0u;
    SurfaceVoxel sv = readSurface(voxelLinearIndex(voxel));
    return sv.face[face];
}

// Reverse texel/area factor of sampleMaterialFace at the hit's face coordinate.
float lumMaterialFaceInversePdfAt(uint desc, vec2 st) {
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

    if (all(equal(lo % cell, ivec2(0))) && all(equal(hi % cell, ivec2(0)))) {
        ivec2 start = lo / cell, end = hi / cell, dims = end - start;
        float sum = emitterMaterialMass(start, end, 0.0);
        if (sum <= 0.0) return 1.0;
        float prior = sum / (32.0 * float(dims.x * dims.y));
        float total = emitterMaterialMass(start, end, prior);
        ivec2 chosen = clamp(ivec2(floor(px / vec2(cell))), start, end - ivec2(1));
        float cellMass = emitterMaterialMass(chosen, chosen + ivec2(1), prior);
        ivec2 a = chosen * cell;
        ivec2 b = min((chosen + ivec2(1)) * cell, hi);
        ivec2 extent = b - a;
        float n = float(extent.x * extent.y);
        float flux = 0.0;
        for (int y = a.y; y < b.y; ++y)
            for (int x = a.x; x < b.x; ++x)
                flux += luma(emissiveAtlasTexel(ivec2(x, y)).rgb);
        if (flux <= 0.0) return 1.0;
        float prior2 = flux / (32.0 * n);
        float total2 = flux + prior2 * n;
        ivec2 texel = clamp(ivec2(floor(px)), a, b - ivec2(1));
        float weight = prior2 + luma(emissiveAtlasTexel(texel).rgb);
        float density = (cellMass / total) * (weight / total2) * float(dims.x * dims.y) * n;
        return 1.0 / max(density, 1e-20);
    } else {
        ivec2 a = lo, b = hi;
        ivec2 extent = b - a;
        float n = float(extent.x * extent.y);
        float flux = 0.0;
        for (int y = a.y; y < b.y; ++y)
            for (int x = a.x; x < b.x; ++x)
                flux += luma(emissiveAtlasTexel(ivec2(x, y)).rgb);
        ivec2 texel = clamp(ivec2(floor(px)), a, b - ivec2(1));
        if (flux <= 0.0) return 1.0;
        float prior = flux / (32.0 * n);
        float total = flux + prior * n;
        float weight = prior + luma(emissiveAtlasTexel(texel).rgb);
        return total / max(weight * n, 1e-20);
    }
}

float lumReverseInverseAreaPdf(uint rawIdx, TraceHit hit, vec3 receiverWorld) {
    uvec4 shape = lightList.shapes[rawIdx];
    ivec3 voxel = ivec3(floor(lightList.lights[rawIdx].posAndPower.xyz));
    if ((shape.x & EMITTER_CUBE) == 0u) {
        // Triangle/quad emitter: triangle flux CDF * uniform triangle area.
        uint count = shape.x & 0x00ffffffu;
        uint start = shape.y;
        float totalFlux = uintBitsToFloat(shape.z);
        float totalArea = uintBitsToFloat(shape.w);
        if (count == 0u || totalFlux <= 0.0 || totalArea <= 0.0) return 0.0;
        float lower = 0.0;
        for (uint k = 0u; k < count; ++k) {
            uvec2 entry = EMITTER_TRI(start + k);
            float upper = uintBitsToFloat(entry.y);
            if (entry.x == hit.primitive) {
                float triFlux = max(upper - lower, 0.0);
                if (triFlux <= 0.0) return 0.0;
                return totalArea * (totalFlux / triFlux);
            }
            lower = upper;
        }
        return 0.0;
    }
    uint face = normalToFaceIndex(hit.normal);
    uint mask = shape.x & 63u;
    vec3 receiverLocal = worldToVoxelPos(receiverWorld) - vec3(voxel);
    uint faces = frontEmitterFaces(mask, receiverLocal);
    if ((faces & (1u << face)) == 0u) return 0.0;
    uint packedW = shape.z;
    float totalW = 0.0;
    for (uint f = 0u; f < 6u; ++f) {
        if ((faces & (1u << f)) != 0u) totalW += float(max((packedW >> (5u * f)) & 31u, 1u));
    }
    float faceW = float(max((packedW >> (5u * face)) & 31u, 1u));
    float invFacePick = totalW / max(faceW, 1e-6);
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

float lumReverseMisWeight(vec3 xRel, TraceHit hit, float cosY, float bsdfPdf,
                          uint slotIdx, uint gCount, float pNee) {
    if (gCount == 0u || pNee <= 0.0 || cosY <= 0.0) return 1.0;
    uint raw;
    if (!lumEmitterOfHit(hit, raw)) return 1.0;
    float pmf = lumLookupProb(slotIdx, raw);
    if (pmf <= 0.0) return 1.0;
    float invArea = lumReverseInverseAreaPdf(raw, hit, xRel);
    if (invArea <= 1e-12) return 1.0;
    vec3 y = hit.worldPos;
    float qArea = (pNee * pmf) / invArea;
    float r2 = dot(y - xRel, y - xRel);
    float qSolid = qArea * (r2 / max(cosY, 1e-6));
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
    outFace = lumNormalToFace(ng);
    outRoot = 0u; outAlpha = 0.0;
    vec2 jitter = sampleBlueNoiseRG(px, frame);
    uint slot = lumPgLookupOrAllocSlot(xRel, outFace, jitter, allowAlloc);
    if (slot != 0xffffffffu) lumPgReadSlotState(slot, outRoot, outAlpha);
    return slot;
}

#endif

