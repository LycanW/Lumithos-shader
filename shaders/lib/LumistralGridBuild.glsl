#ifndef LIB_LUMISTRAL_GRID_BUILD_GLSL
#define LIB_LUMISTRAL_GRID_BUILD_GLSL

// Per-group scratch for the top-64 reduction, alias table and reverse lookup.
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
shared uint  lumAliasCount;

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

// A ticket owns four tangent probes and one score per compact emitter.
// prepare3_a -> prepare3_b -> prepare4. No feedback or clearing is needed.
// The producer writes every live entry and consumers use the same snapshot.
const uint LUM_PROBE_WORDS = 4u * 2u;
const uint LUM_SCORE_BASE = LIGHT_TAIL_GRID_BASE + LUM_MAX_BUILD_BATCH * LUM_PROBE_WORDS;
#define LUM_GRID_SCORE(job, light) lightList.tail[LUM_SCORE_BASE + (job) * MAX_SCENE_LIGHTS + (light)]

uint lumVisibilityProbeCount(uint lod, bool primary) {
    return (lod <= 1u && primary) ? 4u : ((lod == 0u) ? 1u : 0u);
}

vec3 lumReadGridProbe(uint job, uint i) {
    uint offset = LIGHT_TAIL_GRID_BASE + job * LUM_PROBE_WORDS + 2u * i;
    return uintBitsToFloat(uvec3(lightList.tail[offset], lightList.tail[offset + 1u].x));
}

void lumPlaceGridProbes(uint jobIndex) {
    uvec4 job;
    if (!lumLoadGridJob(jobIndex, job) || EMITTER_SET_SIZE == 0u) return;
    uint lane = gl_LocalInvocationIndex;
    uint slotIdx = job.x;
    uvec2 key = uvec2(job.y, job.z);
    uint flags = job.w;
    ivec3 cell;
    uint face, lod;
    lumUnpackLodKey(key, cell, face, lod);
    float cSize = lumCellSize(lod);
    vec3 cmin = lumCellMinRel(cell, lod);
    vec3 anchor = cmin + uintBitsToFloat(lumSampling.gridAnchor[slotIdx].xyz);
    vec3 faceN = faceIndexToNormal(face);


    uint nVisProbes = lumVisibilityProbeCount(lod, (flags & 1u) != 0u);
    if (nVisProbes > 0u && lane < nVisProbes) {
        const vec2 kTangUV[4] = vec2[4](vec2(0.50, 0.50), vec2(0.22, 0.25), vec2(0.78, 0.30), vec2(0.48, 0.78));
        vec3 T, B, N;
        lumFaceBasis(face, T, B, N);
        vec3 anchorStart = anchor + faceN * 0.04;
        vec3 probe = anchorStart;
        if (lane != 0u) {
            // Signed tangents are centered on the face, not the cell minimum.
            vec2 uv = kTangUV[lane] - 0.5;
            vec3 tangPos = cmin + (vec3(0.5) + T * uv.x + B * uv.y) * cSize;
            vec3 seg = (tangPos - anchor) * (1.0 - abs(faceN));
            float segLen = length(seg);
            if (segLen > 1e-4) {
                vec3 segDir = seg / segLen;
                TraceHit wallHit = traceScene(anchorStart, segDir, 0.0, false);
                float span = (wallHit.hit && wallHit.dist < segLen) ? max(wallHit.dist - 0.05, 0.0) : segLen;
                probe = anchorStart + segDir * span;
            }
        }
        uint offset = LIGHT_TAIL_GRID_BASE + jobIndex * LUM_PROBE_WORDS + 2u * lane;
        lightList.tail[offset] = floatBitsToUint(probe.xy);
        lightList.tail[offset + 1u] = uvec2(floatBitsToUint(probe.z), 0u);
    }
}

// Grid probes aim at a representative point which may be inside the
// emitter. Reaching its sampled surface first is a successful probe.
// The actual NEE connection still tests visibility to its sampled point.
bool lumProbeReachedLight(TraceHit hit, float distanceToCenter, uint raw) {
    if (hit.dist >= distanceToCenter) return true;
    if (!hit.hit || hit.dist <= 0.0) return false;
    ivec3 target = ivec3(floor(lightList.lights[raw].posAndPower.xyz));
    if (any(notEqual(hit.voxel, target))) return false;
    return emitterHitMass(lightList.shapes[raw], hit) > 0.0;
}

// Distribute the individual shadow tests across the GPU. The visibility
// multiplier is in [0,1], so the running top-K cutoff can be applied after
// scoring with exactly the same survivors, tie order and proposal density.
void lumScoreGridLight(uint jobIndex, uint compact) {
    if (compact >= EMITTER_SET_SIZE) return;
    uvec4 job;
    if (!lumLoadGridJob(jobIndex, job)) return;
    uint raw = lightList.compactRawIdx[compact];
    uvec2 key = uvec2(job.y, job.z);
    uint flags = job.w;
    ivec3 cell;
    uint face, lod;
    lumUnpackLodKey(key, cell, face, lod);
    float cSize = lumCellSize(lod);
    vec3 cmin = lumCellMinRel(cell, lod);
    vec3 cmax = cmin + cSize;
    vec3 faceN = faceIndexToNormal(face);

    uint nVisProbes = lumVisibilityProbeCount(lod, (flags & 1u) != 0u);
    const float rayLim = 128.0;
    float w = lumEmitterWeight(raw, cmin, cmax, faceN);
    if (w > 0.0 && nVisProbes > 0u) {
        uint visHits = 0u;
        vec3 pEnd = lumEmitterCenter(raw);
        for (uint pr = 0u; pr < nVisProbes; ++pr) {
            vec3 probe = lumReadGridProbe(jobIndex, pr);
            vec3 delta = pEnd - probe;
            float d2 = dot(delta, delta);
            if (d2 <= 1e-4) {
                visHits += 1u;
            } else {
                float dist = sqrt(d2);
                if (dist <= rayLim) {
                    vec3 dir = delta / dist;
                    if (dot(faceN, dir) > -0.05) {
                        TraceHit wh = traceScene(probe, dir, 0.0, false);
                        if (lumProbeReachedLight(wh, dist, raw)) visHits += 1u;
                    }
                }
            }
        }
        w *= (nVisProbes == 1u)
            ? ((visHits > 0u) ? 1.0 : 0.04)
            : ((float(visHits) + 0.16) / 4.16);
    }
    LUM_GRID_SCORE(jobIndex, compact) = uvec2(raw, floatBitsToUint(w));
}

void lumBuildGridCell(uint jobIndex) {
    uint lane = gl_LocalInvocationIndex;
    uvec4 job;
    if (!lumLoadGridJob(jobIndex, job)) return;
    uint slotIdx = job.x;
    uint lightCount = EMITTER_SET_SIZE;
    if (lightCount == 0u) {
        // The job is consumed even if its last emitter disappeared since enqueue.
        if (lane == 0u) lumSampling.gridSlots[slotIdx].z = 0u;
        return;
    }

    uvec2 key = uvec2(job.y, job.z);
    uint flags = job.w;
    ivec3 cell;
    uint face, lod;
    lumUnpackLodKey(key, cell, face, lod);
    float cSize = lumCellSize(lod);
    vec3 cmin = lumCellMinRel(cell, lod);
    vec3 cmax = cmin + cSize;
    vec3 faceN = faceIndexToNormal(face);

    for (uint i = lane; i < 128u; i += 64u) {
        lumCandIds[i] = 0u;
        lumCandW[i] = -1.0;
        lumHashScratch[i] = 0u;
    }
    if (lane == 0u) {
        lumCellTotal = 0.0;
        lumCellSunHits = 0u;
    }
    barrier();

    bool isPrimJob = (flags & 1u) != 0u;
    const float rayLim = 128.0;
    // The first K slots retain the best candidates. Every subsequent batch
    // overwrites the upper K slots, one per lane. Only the uniform batch index
    // controls the sort barriers, never a count other lanes are still modifying.
    float threshold = 0.0;
    for (uint baseLight = 0u; baseLight < lightCount; baseLight += LUM_GRID_K) {
        uint compact = baseLight + lane;
        uvec2 entry = compact < lightCount ? LUM_GRID_SCORE(jobIndex, compact) : uvec2(0u);
        uint raw = entry.x;
        uint dest = min(baseLight, LUM_GRID_K) + lane;
        float w = uintBitsToFloat(entry.y);
        float score = w > threshold ? w : -1.0;
        lumCandIds[dest] = raw;
        lumCandW[dest] = score;
        barrier();

        // Wait for the second batch when the first fits without pruning.
        if (baseLight != 0u || lightCount <= LUM_GRID_K) {
            lumSortCand128Desc(lane);
            threshold = max(lumCandW[LUM_GRID_K - 1u], 0.0);
        }
    }

    if (lane == 0u) {
        uint finalN = LUM_GRID_K;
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
                uint eid = emitterWorldKey(lumCandIds[i]);
                for (uint probe = 0u; probe < LUM_GRID_HASH_SIZE; ++probe) {
                    uint h = lumGridHashIndex(eid, probe);
                    if (lumHashScratch[h] == 0u) {
                        lumHashScratch[h] = (eid << 8u) | (i + 1u);
                        break;
                    }
                }
            }
        } else {
            finalN = 0u;
        }
        lumAliasCount = finalN;
        lumCellTotal = total;
    }
    barrier();

    uint nOut = lumAliasCount;
    if (lane < LUM_GRID_K) {
        if (lane < nOut) {
            lumSampling.pages[slotIdx].aliases[lane] = uvec4(
                floatBitsToUint(lumVoseThresh[lane]),
                emitterWorldKey(lumCandIds[lane]),
                lumVosePartner[lane],
                floatBitsToUint(lumVoseProbs[lane])
            );
        } else {
            lumSampling.pages[slotIdx].aliases[lane] = uvec4(0u);
        }
    }
    lumSampling.pages[slotIdx].reverseHash[lane] = lumHashScratch[lane];
    lumSampling.pages[slotIdx].reverseHash[lane + 64u] = lumHashScratch[lane + 64u];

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
        lumSampling.gridAnchor[slotIdx].w = lightList.emitterRevision;
        uint state = LUM_READY_BIT | (isPrimJob ? LUM_PRIMARY_BIT : 0u);
        lumSampling.gridSlots[slotIdx].z = state | (sun4 << 24u) | (irr16 << 8u) | nOut;
    }
    barrier();
}

#endif
