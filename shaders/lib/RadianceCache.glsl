#ifndef LIB_RADIANCE_CACHE_GLSL
#define LIB_RADIANCE_CACHE_GLSL

#include "/lib/Resources.glsl"

// ============================================================================
// World-Space 4-Way Set-Associative Surface Hash Cache
// - Stores directed surface patches keyed by (worldCell, faceIdx, distanceLOD):
//   0.5m near-field, 1.0m mid-field, 2.0m far-field, 4.0m horizon!
// - Full linear FP16 RGB irradiance per face (zero L1 SH chroma collapse, zero wall bleed!).
// - Shading reads published 64-byte buckets. Requests are resolved after shading.
// ============================================================================

const vec3 scLodBoundary = vec3(14.0, 36.0, 80.0);
const vec3 scLodBoundarySq = scLodBoundary * scLodBoundary;

uint scSelectLod(vec3 worldPos) {
    float d2 = dot(worldPos, worldPos);
    if (d2 < scLodBoundarySq.x) return 0u;
    if (d2 < scLodBoundarySq.y) return 1u;
    if (d2 < scLodBoundarySq.z) return 2u;
    return 3u;
}

float scCellSize(uint lod) {
    return 0.5 * float(1u << lod);
}

uint scNormalToFace(vec3 n) {
    vec3 a = abs(n);
    if (a.x >= a.y && a.x >= a.z) return n.x >= 0.0 ? 0u : 1u;
    if (a.y >= a.z)               return n.y >= 0.0 ? 2u : 3u;
    return n.z >= 0.0 ? 4u : 5u;
}

void scFaceBasis(uint faceIdx, out vec3 N, out vec3 T, out vec3 B) {
    if (faceIdx == 0u)      { N = vec3( 1.0,  0.0,  0.0); T = vec3( 0.0,  1.0,  0.0); B = vec3( 0.0,  0.0,  1.0); }
    else if (faceIdx == 1u) { N = vec3(-1.0,  0.0,  0.0); T = vec3( 0.0,  1.0,  0.0); B = vec3( 0.0,  0.0, -1.0); }
    else if (faceIdx == 2u) { N = vec3( 0.0,  1.0,  0.0); T = vec3( 1.0,  0.0,  0.0); B = vec3( 0.0,  0.0, -1.0); }
    else if (faceIdx == 3u) { N = vec3( 0.0, -1.0,  0.0); T = vec3( 1.0,  0.0,  0.0); B = vec3( 0.0,  0.0,  1.0); }
    else if (faceIdx == 4u) { N = vec3( 0.0,  0.0,  1.0); T = vec3( 1.0,  0.0,  0.0); B = vec3( 0.0,  1.0,  0.0); }
    else                    { N = vec3( 0.0,  0.0, -1.0); T = vec3(-1.0,  0.0,  0.0); B = vec3( 0.0,  1.0,  0.0); }
}

ivec3 scWorldCell(vec3 worldPos, vec3 normal, uint lod) {
    float cSize = scCellSize(lod);
    vec3 shifted = worldPos + cameraPositionFract + normal * (0.04 * cSize);
    if (lod == 0u) {
        return ((cameraPositionInt & 255) << 1) + ivec3(floor(shifted * 2.0));
    }
    int shift = int(lod - 1u);
    return (cameraPositionInt + ivec3(floor(shifted))) >> shift;
}

// 100% lossless bijective 32-bit surface key:
// bits [0..8] = cell.x, [9..17] = cell.y, [18..26] = cell.z, [27..29] = faceIdx+1 (1..6, never 0!), [30..31] = lod
uint scPackKey(ivec3 cell, uint faceIdx, uint lod) {
    uint kx = uint(cell.x) & 511u;
    uint ky = uint(cell.y) & 511u;
    uint kz = uint(cell.z) & 511u;
    return kx | (ky << 9u) | (kz << 18u) | ((faceIdx + 1u) << 27u) | ((lod & 3u) << 30u);
}

void scUnpackKey(uint key, out ivec3 modCell, out uint faceIdx, out uint lod) {
    modCell = ivec3(int(key & 511u), int((key >> 9u) & 511u), int((key >> 18u) & 511u));
    faceIdx = ((key >> 27u) & 7u) - 1u;
    lod     = (key >> 30u) & 3u;
}

vec3 scCellCenter(ivec3 cell, uint lod) {
    if (lod == 0u) {
        ivec3 cameraCell = (cameraPositionInt & 255) << 1;
        ivec3 relative = ((cell - cameraCell + 256) & 511) - 256;
        return (vec3(relative) + 0.5) * 0.5 - cameraPositionFract;
    }
    int shift = int(lod - 1u);
    ivec3 cameraCell = cameraPositionInt >> shift;
    ivec3 relative = ((cell - (cameraCell & 511) + 256) & 511) - 256;
    ivec3 origin = (cameraCell + relative) << shift;
    return vec3(origin - cameraPositionInt) - cameraPositionFract + 0.5 * scCellSize(lod);
}

uint scSurfaceAddress(uint slot) {
    return SC_TOTAL_SLOTS + SC_TOTAL_SLOTS / 2u + 2u * slot;
}

// Only the first real hit requesting this slot writes the point and normal.
// The lighting pass consumes both words after the request has been published.
void scStoreSurface(uint slot, uint key, vec3 worldPos, vec3 normal) {
    ivec3 cell;
    uint face, lod;
    scUnpackKey(key, cell, face, lod);
    vec3 offset = worldPos - scCellCenter(cell, lod);
    uint addr = scSurfaceAddress(slot);
    scWork.words[addr] = packHalf2x16(offset.xy);
    scWork.words[addr + 1u] = packHalf2x16(vec2(offset.z, 0.0)) | (packNormal16(normal) << 16u);
}

vec3 scSurfaceOrigin(uint slot, vec3 center, out vec3 normal) {
    uint addr = scSurfaceAddress(slot);
    uint zn = scWork.words[addr + 1u];
    normal = unpackNormal16(zn >> 16u);
    vec3 offset = vec3(unpackHalf2x16(scWork.words[addr]), unpackHalf2x16(zn & 65535u).x);
    return center + offset + normal * 0.003;
}

uint scHashBucket(uint key) {
    uint h = key * 0x9E3779B9u;
    h ^= h >> 16u;
    h *= 0x45D9F3Bu;
    h ^= h >> 16u;
    return h & (SC_NUM_BUCKETS - 1u);
}

uint scPackGuideUV(vec3 dir, uint faceIdx) {
    vec3 N, T, B;
    scFaceBasis(faceIdx, N, T, B);
    float tx = clamp(dot(dir, T), -1.0, 1.0);
    float ty = clamp(dot(dir, B), -1.0, 1.0);
    // Even scale 14.0 maps exact center 0.0 -> 7 without rounding bias.
    uint u4 = uint(clamp(round((tx * 0.5 + 0.5) * 14.0), 0.0, 14.0));
    uint v4 = uint(clamp(round((ty * 0.5 + 0.5) * 14.0), 0.0, 14.0));
    return u4 | (v4 << 4u);
}

vec3 scUnpackGuideDir(uint uv8, uint faceIdx) {
    vec3 N, T, B;
    scFaceBasis(faceIdx, N, T, B);
    float tx = float(uv8 & 15u) * (2.0 / 14.0) - 1.0;
    float ty = float((uv8 >> 4u) & 15u) * (2.0 / 14.0) - 1.0;
    float r2 = tx * tx + ty * ty;
    if (r2 > 0.96) {
        float s = sqrt(0.96 / r2);
        tx *= s;
        ty *= s;
        r2 = 0.96;
    }
    float tz = sqrt(max(1.0 - r2, 0.04));
    return normalize(T * tx + B * ty + N * tz);
}

// Helper: true iff world-space block coordinate is an opaque Track-1 solid full cube.
bool scIsSolidCubeBlock(ivec3 worldBlock) {
    #ifdef STAGE_VOXEL_GRID_WRITE
        return false;
    #else
        ivec3 vPos = (worldBlock - cameraPositionInt) + ivec3(VOXEL_RES_XZ / 2, VOXEL_RES_Y / 2, VOXEL_RES_XZ / 2);
        return cellIsOpaqueCube(vPos);
    #endif
}

bool scCellVisibleFromBase(ivec3 baseWorldBlock, ivec3 candWorldBlock, uint lod) {
    if (lod > 1u || all(equal(baseWorldBlock, candWorldBlock))) return true;
    if (scIsSolidCubeBlock(candWorldBlock)) return false;
    ivec3 d = candWorldBlock - baseWorldBlock;
    int manhattan = abs(d.x) + abs(d.y) + abs(d.z);
    if (manhattan > 1) {
        if (d.x != 0 && scIsSolidCubeBlock(baseWorldBlock + ivec3(d.x, 0, 0))) return false;
        if (d.y != 0 && scIsSolidCubeBlock(baseWorldBlock + ivec3(0, d.y, 0))) return false;
        if (d.z != 0 && scIsSolidCubeBlock(baseWorldBlock + ivec3(0, 0, d.z))) return false;
    }
    return true;
}

uint scFindSlot(uint key, out uint emptyMask) {
    uint base = scHashBucket(key) * SC_BUCKET_SIZE;
    emptyMask = 0u;
    for (uint i = 0u; i < SC_BUCKET_SIZE; ++i) {
        uint slot = base + i;
        uint stored = scTable.entries[slot].key;
        if (stored == key) return slot;
        if (stored == 0u) emptyMask |= 1u << i;
    }
    return SC_TOTAL_SLOTS;
}

uint scRequestSurface(uint key, vec3 worldPos, vec3 normal) {
    uint emptyMask;
    uint slot = scFindSlot(key, emptyMask);
    if (slot != SC_TOTAL_SLOTS) {
        if (atomicExchange(scWork.words[slot], key) == 0u) scStoreSurface(slot, key, worldPos, normal);
        return slot;
    }
    // Competing keys claim the immutable set of empty slots in the same order.
    uint base = scHashBucket(key) * SC_BUCKET_SIZE;
    while (emptyMask != 0u) {
        slot = base + uint(findLSB(emptyMask));
        uint claimed = atomicCompSwap(scWork.words[slot], 0u, key);
        if (claimed == 0u) scStoreSurface(slot, key, worldPos, normal);
        if (claimed == 0u || claimed == key) break;
        emptyMask &= emptyMask - 1u;
    }
    return SC_TOTAL_SLOTS;
}

bool scLoadSlot(uint slot, out vec3 rad, out uint accum, out uint guideUV, out float guideRho) {
    rad = vec3(0.0);
    accum = 0u;
    guideUV = 0x77u;
    guideRho = 0.0;
    if (slot == SC_TOTAL_SLOTS) return false;
    uint meta = scTable.entries[slot].meta;
    uvec2 words = scTable.entries[slot].rad;
    accum = meta & 1023u;
    guideUV = meta >> 24u;
    vec2 bg = unpackHalf2x16(words.y);
    rad = max(vec3(unpackHalf2x16(words.x), bg.x), vec3(0.0));
    guideRho = saturate(bg.y);
    return accum > 0u;
}

uint scFindSlot(uint key) {
    uint unused;
    return scFindSlot(key, unused);
}

bool scReadSlot(uint key, out vec3 rad, out uint accum, out uint guideUV, out float guideRho) {
    return scLoadSlot(scFindSlot(key), rad, accum, guideUV, guideRho);
}

// O(1) Surface Cache lookup with coarser-LOD cold fallback (for diffuse bounce, water, debug view).
vec3 queryRadianceCache(vec3 worldPos, vec3 normal, uint rank, bool allowInsert) {
    uint lod = scSelectLod(worldPos);
    uint faceIdx = scNormalToFace(normal);
    ivec3 cell = scWorldCell(worldPos, normal, lod);
    uint key = scPackKey(cell, faceIdx, lod);

    vec3 rad;
    uint accum, gUV;
    float gRho;
    uint slot = allowInsert ? scRequestSurface(key, worldPos, normal) : scFindSlot(key);
    bool hit = scLoadSlot(slot, rad, accum, gUV, gRho);
    if (hit && accum >= 3u) return rad;

    // Coarser LOD read-only fallback avoids black pop-in on newly seen 0.5m patches!
    if (lod < 3u) {
        uint pLod = lod + 1u;
        ivec3 pCell = scWorldCell(worldPos, normal, pLod);
        vec3 pRad;
        uint pAccum, pGUV;
        float pGRho;
        if (scReadSlot(scPackKey(pCell, faceIdx, pLod), pRad, pAccum, pGUV, pGRho) && pAccum >= 2u) {
            return hit ? mix(pRad, rad, float(accum) * (1.0 / 3.0)) : pRad;
        }
    }
    return rad;
}

// Tangent-plane blue-noise jittered O(1) lookup (eliminates cell grid seams while staying wall-safe!).
vec3 queryRadianceCacheStochastic(vec3 worldPos, vec3 normal, uint rank, vec2 rand) {
    uint lod = scSelectLod(worldPos);
    uint faceIdx = scNormalToFace(normal);
    float cSize = scCellSize(lod);

    vec3 baseShift = worldPos + cameraPositionFract + normal * (0.04 * cSize);
    ivec3 baseBlock = cameraPositionInt + ivec3(floor(baseShift));

    vec3 N, T, B;
    scFaceBasis(faceIdx, N, T, B);
    float phi = TWO_PI * rand.x;
    float r = 0.45 * cSize * sqrt(rand.y);
    vec3 jPos = worldPos + T * (r * cos(phi)) + B * (r * sin(phi));

    ivec3 candBlock = cameraPositionInt + ivec3(floor(jPos + cameraPositionFract + normal * (0.04 * cSize)));
    vec3 queryPos = scCellVisibleFromBase(baseBlock, candBlock, lod) ? jPos : worldPos;

    ivec3 cell = scWorldCell(worldPos, normal, lod);
    uint key = scPackKey(cell, faceIdx, lod);

    vec3 rad;
    uint accum, gUV;
    float gRho;
    bool hit = scLoadSlot(scRequestSurface(key, worldPos, normal), rad, accum, gUV, gRho);
    uint tapKey = scPackKey(scWorldCell(queryPos, normal, lod), faceIdx, lod);
    if (tapKey != key) {
        vec3 tapRad;
        uint tapAccum;
        if (scReadSlot(tapKey, tapRad, tapAccum, gUV, gRho) && tapAccum >= 3u) return tapRad;
    }
    if (hit && accum >= 3u) return rad;

    if (lod < 3u) {
        uint pLod = lod + 1u;
        ivec3 pCell = scWorldCell(worldPos, normal, pLod);
        vec3 pRad;
        uint pAccum, pGUV;
        float pGRho;
        if (scLoadSlot(scRequestSurface(scPackKey(pCell, faceIdx, pLod), worldPos, normal), pRad, pAccum, pGUV, pGRho) && pAccum >= 2u) {
            return hit ? mix(pRad, rad, float(accum) * (1.0 / 3.0)) : pRad;
        }
    }
    return rad;
}

// Interpolate measured irradiance from coplanar surface patches.
vec4 scSampleSurfaceLod(vec3 worldPos, vec3 normal, uint faceIdx, uint lod) {
    float cSize = scCellSize(lod);

    vec3 N, T, B;
    scFaceBasis(faceIdx, N, T, B);
    // Use strictly positive canonical tangent axes so [minCell, minCell + ax0 + ax1] brackets fCell!
    ivec3 ax0 = ivec3(round(abs(T)));
    ivec3 ax1 = ivec3(round(abs(B)));

    vec3 shifted = worldPos + cameraPositionFract + normal * (0.04 * cSize);
    ivec3 baseBlock = cameraPositionInt + ivec3(floor(shifted));
    ivec3 centerCell = scWorldCell(worldPos, normal, lod);
    uint centerSlot = scRequestSurface(scPackKey(centerCell, faceIdx, lod), worldPos, normal);

    vec3 fCell;
    if (lod == 0u) {
        fCell = vec3((cameraPositionInt & 255) << 1) + shifted * 2.0 - 0.5;
    } else {
        int shift = int(lod - 1u);
        ivec3 localBase = cameraPositionInt - ((cameraPositionInt >> shift) << shift);
        fCell = vec3(cameraPositionInt >> shift) + (vec3(localBase) + shifted) / cSize - 0.5;
    }
    ivec3 minCell = ivec3(floor(fCell));
    vec3 frac3 = fCell - vec3(minCell);
    vec2 tf = vec2(dot(frac3, vec3(ax0)), dot(frac3, vec3(ax1)));
    // Keep the fixed normal-axis cell identical to centerCell so bilinear taps stay strictly coplanar!
    vec3 nAbs = abs(N);
    if (nAbs.x > 0.5)      minCell.x = centerCell.x;
    else if (nAbs.y > 0.5) minCell.y = centerCell.y;
    else                   minCell.z = centerCell.z;

    vec3 sumRad = vec3(0.0);
    float sumW = 0.0;

    for (int j = 0; j < 2; ++j) {
        for (int i = 0; i < 2; ++i) {
            float bw = (i == 0 ? 1.0 - tf.x : tf.x) * (j == 0 ? 1.0 - tf.y : tf.y);
            ivec3 c = minCell + ax0 * i + ax1 * j;
            bool isCenter = all(equal(c, centerCell));

            if (!isCenter && lod <= 1u) {
                vec3 tapPos = worldPos + vec3(ax0) * ((float(i) - tf.x) * cSize) + vec3(ax1) * ((float(j) - tf.y) * cSize);
                ivec3 tapBlock = cameraPositionInt + ivec3(floor(tapPos + cameraPositionFract + normal * (0.04 * cSize)));
                if (!scCellVisibleFromBase(baseBlock, tapBlock, lod)) continue;
            }

            vec3 r;
            uint accum, gUV;
            float gRho;
            uint slot = isCenter ? centerSlot : scFindSlot(scPackKey(c, faceIdx, lod));
            bool tapHit = scLoadSlot(slot, r, accum, gUV, gRho);
            if (tapHit) {
                float w = bw * smoothstep(0.0, 6.0, float(accum));
                sumRad += r * w;
                sumW   += w;
            } else if (lod < 3u && isCenter) {
                ivec3 pc = scWorldCell(worldPos, normal, lod + 1u);
                vec3 pr;
                uint pAccum, pGUV;
                float pGRho;
                if (scReadSlot(scPackKey(pc, faceIdx, lod + 1u), pr, pAccum, pGUV, pGRho)) {
                    float w = bw * 0.6 * smoothstep(0.0, 6.0, float(pAccum));
                    sumRad += pr * w;
                    sumW   += w;
                }
            }
        }
    }

    return vec4(sumRad, sumW);
}

vec3 queryRadianceCacheSmooth(vec3 worldPos, vec3 normal) {
    uint firstLod = scSelectLod(worldPos);
    uint lastLod = firstLod;
    uint face = scNormalToFace(normal);
    float blend = 0.0;
    if (firstLod < 3u) {
        float start = scLodBoundary[firstLod] - 2.0 * scCellSize(firstLod + 1u);
        float d2 = dot(worldPos, worldPos);
        if (d2 > start * start) {
            lastLod += 1u;
            blend = smoothstep(start * start, scLodBoundarySq[firstLod], d2);
        }
    }

    // Warm both levels at a boundary, even if one has no published radiance yet.
    vec3 radiance = vec3(0.0);
    bool hasFine = false;
    for (uint lod = firstLod; lod <= lastLod; ++lod) {
        vec4 sum = scSampleSurfaceLod(worldPos, normal, face, lod);
        if (sum.w > 0.0) {
            vec3 value = sum.rgb / sum.w;
            radiance = hasFine ? mix(radiance, value, blend) : value;
            hasFine = true;
        }
    }
    return radiance;
}

// Native Surface-Hemisphere vMF Path Guiding lookup (reads 8-bit tangent-plane dominant direction + concentration).
bool queryRCPathGuide(vec3 worldPos, vec3 normal, bool registerSurface, vec2 jitterRand, out vec3 guideDir, out float guideKappa, out float guideProb) {
    guideDir   = normal;
    guideKappa = 0.0;
    guideProb  = 0.0;

    #ifndef PATH_GUIDING
        if (registerSurface) queryRadianceCache(worldPos, normal, 0u, true);
        return false;
    #endif

    uint lod = scSelectLod(worldPos);
    uint faceIdx = scNormalToFace(normal);
    vec3 queryPos = worldPos;
    if (!registerSurface) {
        float cSize = scCellSize(lod);

        vec3 N, T, B;
        scFaceBasis(faceIdx, N, T, B);
        float phi = TWO_PI * jitterRand.x;
        float r = 0.35 * cSize * sqrt(jitterRand.y);
        vec3 jPos = worldPos + T * (r * cos(phi)) + B * (r * sin(phi));

        ivec3 baseBlock = cameraPositionInt + ivec3(floor(worldPos + cameraPositionFract + normal * (0.04 * cSize)));
        ivec3 candBlock = cameraPositionInt + ivec3(floor(jPos + cameraPositionFract + normal * (0.04 * cSize)));
        if (scCellVisibleFromBase(baseBlock, candBlock, lod)) queryPos = jPos;
    }

    ivec3 cell = scWorldCell(queryPos, normal, lod);
    uint key = scPackKey(cell, faceIdx, lod);

    vec3 rad;
    uint accum, gUV;
    float gRho;
    uint slot = registerSurface ? scRequestSurface(key, worldPos, normal) : scFindSlot(key);
    bool hit = scLoadSlot(slot, rad, accum, gUV, gRho);
    if (hit && accum >= 10u && gRho > 0.14) {
        float conf = saturate((float(accum) - 6.0) / 24.0);
        float rho  = clamp(gRho * conf, 0.0, 0.85);
        if (rho > 0.12) {
            vec3 rawDir = scUnpackGuideDir(gUV, faceIdx);
            if (dot(rawDir, normal) > 0.05) {
                guideDir   = normalize(rawDir + normal * 0.15);
                guideKappa = clamp((3.0 * rho - rho * rho * rho) / max(1.0 - rho * rho, 0.12), 0.5, 6.0);
                guideProb  = clamp(0.55 * rho, 0.0, 0.50);
                return true;
            }
        }
    }
    return false;
}

#endif
