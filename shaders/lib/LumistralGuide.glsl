#ifndef LIB_LUMISTRAL_GUIDE_GLSL
#define LIB_LUMISTRAL_GUIDE_GLSL

#include "/lib/LumistralSamplingStorage.glsl"

// Plan B: Online 8x8 (64-bin) Morton Integer-Telescoping Malley Equal-Cosine
// Path Guiding Quadtree (Luminolith guiding.slang port).
// 32,768-slot 4-way 1m/2m/4m/8m spatial hash grid, stochastic tangent-plane
// jitter, wave-coalesced atomic splatting replaced by plain SSBO atomics,
// packed FP16 EMA, 2D 4-neighbor halo blur, 15% uniform floor, alpha <= 0.65.

vec3 lumPgSquareToMalleyHemi(vec2 uv, uint face) {
    vec2 o = 2.0 * uv - 1.0;
    float r, phi;
    if (o.x == 0.0 && o.y == 0.0) {
        r = 0.0; phi = 0.0;
    } else if (abs(o.x) > abs(o.y)) {
        r = o.x;
        phi = (PI * 0.25) * (o.y / o.x);
    } else {
        r = o.y;
        phi = (PI * 0.5) - (PI * 0.25) * (o.x / o.y);
    }
    float dx = r * cos(phi);
    float dy = r * sin(phi);
    float dz = sqrt(max(0.0, 1.0 - dx * dx - dy * dy));
    vec3 T, B, N;
    lumFaceBasis(face, T, B, N);
    return normalize(T * dx + B * dy + N * dz);
}

vec2 lumPgMalleyHemiToSquare(vec3 w, uint face) {
    vec3 T, B, N;
    lumFaceBasis(face, T, B, N);
    float dx = dot(w, T);
    float dy = dot(w, B);
    float r = min(1.0, sqrt(dx * dx + dy * dy));
    if (r <= 1e-7) return vec2(0.5, 0.5);
    float phi = atan(dy, dx);
    if (phi < -PI * 0.25) phi += TWO_PI;
    float a, b;
    if (phi < PI * 0.25) {
        a = r;
        b = r * (phi / (PI * 0.25));
    } else if (phi < PI * 0.75) {
        b = r;
        a = -r * ((phi - PI * 0.5) / (PI * 0.25));
    } else if (phi < PI * 1.25) {
        a = -r;
        b = -r * ((phi - PI) / (PI * 0.25));
    } else {
        b = -r;
        a = r * ((phi - PI * 1.5) / (PI * 0.25));
    }
    return clamp(0.5 * vec2(a, b) + 0.5, 0.0, 0.999999);
}

uint lumPgMorton3(uint x, uint y) {
    x = (x | (x << 2u)) & 0x33u;
    x = (x | (x << 1u)) & 0x55u;
    y = (y | (y << 2u)) & 0x33u;
    y = (y | (y << 1u)) & 0x55u;
    return x | (y << 1u);
}

uvec2 lumPgDeMorton3(uint m) {
    uint x = m & 0x55u;
    x = (x | (x >> 1u)) & 0x33u;
    x = (x | (x >> 2u)) & 0x0fu;
    uint y = (m >> 1u) & 0x55u;
    y = (y | (y >> 1u)) & 0x33u;
    y = (y | (y >> 2u)) & 0x0fu;
    return uvec2(x, y);
}

uint lumPgDirToLeaf(vec3 w, uint face) {
    vec2 uv = lumPgMalleyHemiToSquare(w, face);
    uint ix = min(uint(uv.x * 8.0), 7u);
    uint iy = min(uint(uv.y * 8.0), 7u);
    return lumPgMorton3(ix, iy);
}

uvec4 lumPgLoad4u16(uint base, uint wordOff) {
    uint w0 = lumSampling.guideTree[base + wordOff];
    uint w1 = lumSampling.guideTree[base + wordOff + 1u];
    return uvec4(w0 & 0xffffu, w0 >> 16u, w1 & 0xffffu, w1 >> 16u);
}

uint lumPgLoad1u16(uint base, uint idx) {
    uint w = lumSampling.guideTree[base + (idx >> 1u)];
    return ((idx & 1u) == 0u) ? (w & 0xffffu) : (w >> 16u);
}

uint lumPgPick4(uvec4 c, inout float target, out uint chosenW) {
    float c0 = float(c.x);
    if (target < c0) { chosenW = c.x; return 0u; }
    target -= c0;
    float c1 = float(c.y);
    if (target < c1) { chosenW = c.y; return 1u; }
    target -= c1;
    float c2 = float(c.z);
    if (target < c2) { chosenW = c.z; return 2u; }
    target -= c2;
    chosenW = c.w;
    return 3u;
}

uint lumPgSelectLod(vec3 p) {
    float r2 = dot(p, p);
    if (r2 < 12.0 * 12.0) return 0u;
    if (r2 < 28.0 * 28.0) return 1u;
    if (r2 < 64.0 * 64.0) return 2u;
    return 3u;
}

uint lumPgLookupOrAllocSlot(vec3 p, uint face, vec2 jitterU, bool allowAlloc) {
    uint lod = lumPgSelectLod(p);
    float cs = float(1u << lod);
    vec3 T, B, N;
    lumFaceBasis(face, T, B, N);
    vec3 pj = p + (T * (jitterU.x - 0.5) + B * (jitterU.y - 0.5)) * (0.65 * cs);
    ivec3 cell = lumCellCoords(pj, lod);
    uvec2 key = lumPackLodKey(cell, face, lod);
    uint bucket = lumHashKey(key) & (LUM_PG_BUCKETS - 1u);
    uint sig = max(1u, lumMixBits((key.x * 0x85ebca6bu) ^ (key.y * 0xc2b2ae35u)));
    uint base = bucket * LUM_PG_WAYS;

    for (uint w = 0u; w < LUM_PG_WAYS; ++w) {
        if (lumSampling.guideMeta[base + w].sig == sig) return base + w;
    }
    if (!allowAlloc) return 0xffffffffu;
    for (uint w = 0u; w < LUM_PG_WAYS; ++w) {
        uint prev = atomicCompSwap(lumSampling.guideMeta[base + w].sig, 0u, sig);
        if (prev == 0u || prev == sig) return base + w;
    }
    uint frameId = uint(frameCounter);
    for (uint w = 0u; w < LUM_PG_WAYS; ++w) {
        uint s = base + w;
        uint cur = lumSampling.guideMeta[s].sig;
        if ((frameId - lumSampling.guideMeta[s].lastFrame) > 24u) {
            uint prev = atomicCompSwap(lumSampling.guideMeta[s].sig, cur, sig);
            if (prev == cur || prev == sig) {
                if (prev != sig) {
                    lumSampling.guideTree[s * LUM_PG_TREE_STRIDE + 44u] = 0u;
                    lumSampling.guideMeta[s].totalSamples = 0.0;
                }
                return s;
            }
        }
    }
    return 0xffffffffu;
}

void lumPgReadSlotState(uint slot, out uint sRoot, out float alphaBase) {
    sRoot = 0u;
    alphaBase = 0.0;
    if (slot >= LUM_PG_SLOTS) return;
    uint tBase = slot * LUM_PG_TREE_STRIDE;
    sRoot = lumSampling.guideTree[tBase + 44u];
    if (sRoot > 0u) alphaBase = uintBitsToFloat(lumSampling.guideTree[tBase + 45u]);
}

vec3 lumPgSampleQuad8(uint slot, uint face, uint sRoot, float uTree, vec2 uSub, out float pdfGuide) {
    uint base = slot * LUM_PG_TREE_STRIDE;
    float target = min(uTree * float(sRoot), float(sRoot) - 1e-4);
    uint w2, w1, w0;
    uint c2 = lumPgPick4(lumPgLoad4u16(base, 40u), target, w2);
    uint c1 = lumPgPick4(lumPgLoad4u16(base, 32u + c2 * 2u), target, w1);
    uint n0 = (c2 << 2u) | c1;
    uint c0 = lumPgPick4(lumPgLoad4u16(base, n0 * 2u), target, w0);
    uint leaf = (n0 << 2u) | c0;

    uvec2 xy = lumPgDeMorton3(leaf);
    vec2 uv = (vec2(xy) + uSub) * (1.0 / 8.0);
    vec3 dir = lumPgSquareToMalleyHemi(uv, face);
    vec3 T, B, N;
    lumFaceBasis(face, T, B, N);
    float cosFace = max(0.0, dot(dir, N));
    pdfGuide = (float(w0) / float(sRoot)) * 64.0 * (cosFace * INV_PI);
    return dir;
}

float lumPgEvalQuad8Pdf(uint slot, uint face, uint sRoot, vec3 dir) {
    if (sRoot == 0u || slot >= LUM_PG_SLOTS) return 0.0;
    vec3 T, B, N;
    lumFaceBasis(face, T, B, N);
    float cosFace = dot(dir, N);
    if (cosFace <= 0.0) return 0.0;
    uint leaf = lumPgDirToLeaf(dir, face);
    uint w0 = lumPgLoad1u16(slot * LUM_PG_TREE_STRIDE, leaf);
    return (float(w0) / float(sRoot)) * 64.0 * (cosFace * INV_PI);
}

// Plain SSBO atomics replace Luminolith's wave-coalesced splat. All samples are kept.
void lumPgSplatSample(uint slot, uint leaf, float dep) {
    if (slot >= LUM_PG_SLOTS) return;
    uint prev = atomicAdd(lumSampling.guideMeta[slot].accumCount, 1u);
    if (prev == 0u) {
        uint qIdx = atomicAdd(lumSampling.guideControl[0], 1u);
        if (qIdx < LUM_PG_SLOTS) lumSampling.guideDirty[qIdx] = slot;
    }
    if (dep > 1e-5) {
        uint val = uint(round(min(dep, 16.0) * LUM_PG_RAD_SCALE));
        if (val > 0u) atomicAdd(lumSampling.guideAccum[slot * 64u + (leaf & 63u)], val);
    }
}

// ---- Resolve dirty 8x8 guiding cells (1 workgroup = 1 dirty cell, compute only) ----
#ifdef LUMISTRAL_SAMPLING_BUILD
shared float lumPgEma[64];
shared float lumPgGrid[64];
shared float lumPgL1[16];
shared float lumPgW[64];
shared uint  lumPgQ0[64];
shared uint  lumPgQ1[16];
shared uint  lumPgQ2[4];

void lumPgResolveCell(uint slot, uint lane) {
    bool valid = slot < LUM_PG_SLOTS;
    uint safeSlot = valid ? slot : 0u;
    uint accumCnt = 0u;
    float oldTotal = 0.0;
    if (valid) {
        accumCnt = lumSampling.guideMeta[slot].accumCount;
        oldTotal = lumSampling.guideMeta[slot].totalSamples;
    }
    bool doResolve = valid && (accumCnt != 0u);

    uint radBase = safeSlot * 64u;
    uint rawAcc = doResolve ? lumSampling.guideAccum[radBase + lane] : 0u;
    if (doResolve) lumSampling.guideAccum[radBase + lane] = 0u;

    bool fresh = (oldTotal <= 0.0);
    vec2 emaPair = doResolve ? unpackHalf2x16(lumSampling.guideEma[safeSlot * 32u + (lane >> 1u)]) : vec2(0.0);
    float oldEma = fresh ? 0.0 : (((lane & 1u) == 0u) ? emaPair.x : emaPair.y);
    float frameRad = doResolve ? (float(rawAcc) * (1.0 / LUM_PG_RAD_SCALE)) / float(accumCnt) : 0.0;
    float newTotal = min(oldTotal + float(accumCnt), 8192.0);
    float blend = max(float(accumCnt) / max(newTotal, 1.0), 0.125);
    float ema = doResolve ? min(mix(oldEma, frameRad, blend), 65000.0) : 0.0;
    lumPgEma[lane] = ema;

    uvec2 xy = lumPgDeMorton3(lane);
    lumPgGrid[xy.y * 8u + xy.x] = ema;
    barrier();

    if (doResolve && lane < 32u) {
        lumSampling.guideEma[safeSlot * 32u + lane] = packHalf2x16(vec2(lumPgEma[lane * 2u], lumPgEma[lane * 2u + 1u]));
    }

    if (lane < 16u) {
        uint b = lane * 4u;
        lumPgL1[lane] = 0.25 * (lumPgEma[b] + lumPgEma[b + 1u] + lumPgEma[b + 2u] + lumPgEma[b + 3u]);
    }
    barrier();

    float meanAll = 0.0;
    for (uint i = 0u; i < 16u; ++i) meanAll += lumPgL1[i];
    meanAll *= (1.0 / 16.0);

    int ix = int(xy.x), iy = int(xy.y);
    float c  = lumPgGrid[iy * 8 + ix];
    float nL = lumPgGrid[iy * 8 + max(ix - 1, 0)];
    float nR = lumPgGrid[iy * 8 + min(ix + 1, 7)];
    float nD = lumPgGrid[max(iy - 1, 0) * 8 + ix];
    float nU = lumPgGrid[min(iy + 1, 7) * 8 + ix];
    float blurred = 0.60 * c + 0.10 * (nL + nR + nD + nU);

    float wFine = saturate((newTotal - 16.0) / 96.0);
    float smoothed = mix(lumPgL1[lane >> 2u], blurred, wFine);
    lumPgW[lane] = doResolve ? (smoothed + 0.15 * max(meanAll, 1e-6)) : 0.0;
    barrier();

    if (lane < 16u) {
        uint b = lane * 4u;
        lumPgL1[lane] = lumPgW[b] + lumPgW[b + 1u] + lumPgW[b + 2u] + lumPgW[b + 3u];
    }
    barrier();
    float totalW = 0.0;
    for (uint i = 0u; i < 16u; ++i) totalW += lumPgL1[i];

    float p = (totalW > 1e-12) ? (lumPgW[lane] / totalW) : (1.0 / 64.0);
    lumPgQ0[lane] = max(1u, uint(round(p * 64000.0)));
    lumPgW[lane] = p * p;
    barrier();

    if (lane < 16u) {
        uint b = lane * 4u;
        lumPgQ1[lane] = lumPgQ0[b] + lumPgQ0[b + 1u] + lumPgQ0[b + 2u] + lumPgQ0[b + 3u];
        lumPgL1[lane] = lumPgW[b] + lumPgW[b + 1u] + lumPgW[b + 2u] + lumPgW[b + 3u];
    }
    barrier();
    if (lane < 4u) {
        uint b = lane * 4u;
        lumPgQ2[lane] = lumPgQ1[b] + lumPgQ1[b + 1u] + lumPgQ1[b + 2u] + lumPgQ1[b + 3u];
    }
    barrier();

    if (!doResolve) return;
    uint tBase = safeSlot * LUM_PG_TREE_STRIDE;
    if (lane < 32u) {
        lumSampling.guideTree[tBase + lane] = lumPgQ0[lane * 2u] | (lumPgQ0[lane * 2u + 1u] << 16u);
    } else if (lane < 40u) {
        uint i = lane - 32u;
        lumSampling.guideTree[tBase + lane] = lumPgQ1[i * 2u] | (lumPgQ1[i * 2u + 1u] << 16u);
    } else if (lane < 42u) {
        uint i = lane - 40u;
        lumSampling.guideTree[tBase + lane] = lumPgQ2[i * 2u] | (lumPgQ2[i * 2u + 1u] << 16u);
    } else if (lane == 44u) {
        uint sRoot = lumPgQ2[0] + lumPgQ2[1] + lumPgQ2[2] + lumPgQ2[3];
        float sumP2 = 0.0;
        for (uint i = 0u; i < 16u; ++i) sumP2 += lumPgL1[i];
        float effRatio = saturate(1.0 - (1.0 / max(64.0 * sumP2, 1.0)));
        float conf = saturate((newTotal - 16.0) / 80.0);
        float alphaBase = (meanAll > 1e-6) ? (0.65 * conf * saturate(effRatio * 1.6)) : 0.0;
        lumSampling.guideTree[tBase + 44u] = sRoot;
        lumSampling.guideTree[tBase + 45u] = floatBitsToUint(alphaBase);
        lumSampling.guideMeta[safeSlot].accumCount = 0u;
        lumSampling.guideMeta[safeSlot].totalSamples = newTotal;
        lumSampling.guideMeta[safeSlot].lastFrame = uint(frameCounter);
    }
}
#endif

#endif

