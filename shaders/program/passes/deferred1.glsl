// Pass: NEE-AT Direct Local-Light Sampling (Screen-Tile Temporal Feedback + Flux-Weighted Spatial Grid MIS)
// A workgroup can span the entire grid at depth discontinuities.
#include "/lib/EmitterSampling.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
#include "/lib/DiffuseReceiver.glsl"

layout(rgba16f) uniform image2D colorimg3;

const float NEE_FEEDBACK_ALPHA = 0.75;
#ifndef NEE_AT_SAMPLES
#define NEE_AT_SAMPLES 1
#endif

shared ivec3 sMinV, sMaxV;
shared uint sHasValid;
shared float sAnchorX, sAnchorY, sAnchorZ;
shared int sCellCount;
// Emitter tickets already bound cell IDs to 16 bits. Pack pairs, keeping the CDF in FP32.
shared uint sCellIdWords[(LIGHT_CELL_TOTAL + 1u) / 2u];
shared float sCellCdf[LIGHT_CELL_TOTAL];
shared float sCellTotal;

shared uint sTileCompact[NEE_TILE_K];
shared float sTileGridPdf[NEE_TILE_K];
shared float sTileW[NEE_TILE_K];
shared float sTileCdf[NEE_TILE_K];
shared float sTileTotal;

uint neeTileHash(uint key) {
    uint h = (key ^ (key >> 16u)) * 0x45d9f3bu;
    return (h ^ (h >> 16u)) & (NEE_TILE_K - 1u);
}

void recordTileFeedbackGlobal(uint tileBase, uint key, uint weight) {
    if (key == 0u || weight == 0u) return;
    uint h = neeTileHash(key);
    for (uint probe = 0u; probe < 2u; ++probe) {
        uint idx = tileBase + ((h + probe) & (NEE_TILE_K - 1u));
        uint prev = atomicCompSwap(NEE_TILE(idx).x, 0u, key);
        if (prev == 0u || prev == key) {
            atomicAdd(NEE_TILE(idx).y, weight);
            return;
        }
    }
}

float evalTilePdf(uint compactIdx) {
    if (sTileTotal <= 0.0) return 0.0;
    float w = 0.0;
    for (uint k = 0u; k < NEE_TILE_K; ++k) {
        if (sTileCompact[k] == compactIdx) w += sTileW[k];
    }
    return w / sTileTotal;
}

uint sampleTileSlot(float u) {
    float draw = clamp(u, 0.0, 0.99999994) * sTileTotal;
    for (uint k = 0u; k < NEE_TILE_K; ++k) {
        if (sTileW[k] > 0.0 && draw < sTileCdf[k]) return k;
    }
    for (int k = int(NEE_TILE_K) - 1; k >= 0; --k) {
        if (sTileW[k] > 0.0) return uint(k);
    }
    return EMITTER_INVALID_INDEX;
}

// Single writer, consecutive indices. Always publish the partial last word.
void storeWorkgroupCellId(int i, uint id, inout uint word) {
    word = (i & 1) == 0 ? id : (word | (id << 16u));
    sCellIdWords[i >> 1] = word;
}

uint workgroupCellId(int i) {
    return bitfieldExtract(sCellIdWords[i >> 1], (i & 1) * 16, 16);
}

float cellProbability(int i) {
    float lower = (i == 0) ? 0.0 : sCellCdf[i - 1];
    return (sCellCdf[i] - lower) / sCellTotal;
}

// Evaluate the same CDF intervals once per reprojected light, including cells
// outside this workgroup's distribution (zero probability).
float feedbackGridPdf(uint compactIdx) {
    if (compactIdx == EMITTER_INVALID_INDEX || sCellTotal <= 0.0) return 0.0;
    uint raw = lightList.compactRawIdx[compactIdx];
    uint id = decodeEmitterTicket(lightList.pending[raw]).x;
    int lo = 0, hi = sCellCount;
    while (lo < hi) {
        int mid = (lo + hi) / 2;
        if (workgroupCellId(mid) < id) lo = mid + 1;
        else hi = mid;
    }
    if (lo >= sCellCount || workgroupCellId(lo) != id) return 0.0;
    uvec4 meta = lightList.cellMeta[id];
    return cellProbability(lo) * lightProbability(compactIdx, meta.x, uintBitsToFloat(meta.z));
}

uint sampleWorkgroupGridLight(float uCell, float uLight, out float outGridPdf) {
    outGridPdf = 0.0;
    if (sCellTotal <= 0.0 || sCellCount <= 0) return EMITTER_INVALID_INDEX;
    float draw = clamp(uCell, 0.0, 0.99999994) * sCellTotal;
    int chosen = sCellCount - 1;
    for (int i = 0; i < sCellCount; ++i) {
        if (draw < sCellCdf[i]) {
            chosen = i;
            break;
        }
    }
    float lightProb;
    uint compactIdx = sampleLightInCell(workgroupCellId(chosen), uLight, lightProb);
    if (compactIdx == EMITTER_INVALID_INDEX || lightProb <= 0.0) return EMITTER_INVALID_INDEX;
    outGridPdf = cellProbability(chosen) * lightProb;
    return compactIdx;
}

// Preserve the blue-noise rank in the high byte and stratify inside its bin.
// A fixed 8-bit midpoint would leave narrow light CDF intervals unreachable.
vec2 sampleEmitterBlueNoise(ivec2 px, int seq) {
    vec2 rank = floor(sampleBlueNoiseRG(px, seq) * 256.0);
    uint bits = emitterRandomBits(uint(px.x) + uint(px.y) * 65536u + uint(seq) * 0x9e3779b9u);
    vec2 sub = vec2(bits & 65535u, bits >> 16u) * (1.0 / 65536.0);
    return (rank + sub) * (1.0 / 256.0);
}

// One lane per 4x4 quadrant every frame. Rotate the phase across 16-frame
// cycles so every lane also visits each sparse receiver phase.
bool writesFeedback() {
    uint phase = uint(frameCounter) + (uint(frameCounter) >> 4u)
               + gl_WorkGroupID.x * 5u + gl_WorkGroupID.y * 11u;
    uint local = (gl_LocalInvocationID.x & 3u) + (gl_LocalInvocationID.y & 3u) * 4u;
    return local == (phase & 15u);
}

void main() {
    if (!hasEmitterCandidates()) return;

    uint lane = gl_LocalInvocationIndex;
    ivec2 bnPx = ivec2(gl_GlobalInvocationID.xy);
    ivec2 px = diffusePixel(bnPx);
    ivec2 res = ivec2(screenSize());
    bool isValid = all(lessThan(px, res));

    vec3 viewPos = vec3(0.0);
    vec3 worldPos = vec3(0.0);
    vec3 geoNormal = vec3(0.0, 1.0, 0.0);
    vec3 shadeNormal = vec3(0.0, 1.0, 0.0);
    vec3 vPos = vec3(0.0);
    if (isValid) {
        isValid = loadDiffuseReceiver(px, viewPos, worldPos, geoNormal, shadeNormal)
               && rasterDiffuseWeights(worldPos).y < 1.0;
        if (isValid) {
            vPos = worldToVoxelPos(diffuseRayOrigin(viewPos, worldPos, geoNormal));
            isValid = inVoxelBounds(ivec3(floor(vPos)));
        }
    }

    if (lane == 0u) {
        sMinV = ivec3(1000000);
        sMaxV = ivec3(-1000000);
        sHasValid = 0u;
        sCellCount = 0;
        sCellTotal = 0.0;
        sTileTotal = 0.0;
    }
    barrier();

    if (isValid) {
        ivec3 lo = ivec3(floor(vPos));
        ivec3 hi = lo + 1;
        atomicMin(sMinV.x, lo.x); atomicMin(sMinV.y, lo.y); atomicMin(sMinV.z, lo.z);
        atomicMax(sMaxV.x, hi.x); atomicMax(sMaxV.y, hi.y); atomicMax(sMaxV.z, hi.z);
        if (atomicExchange(sHasValid, 1u) == 0u) {
            sAnchorX = worldPos.x;
            sAnchorY = worldPos.y;
            sAnchorZ = worldPos.z;
        }
    }
    barrier();
    if (sHasValid == 0u) return;

    int shift = neeTileShift(res);
    int mask = (1 << shift) - 1;
    // Exact workgroup origin in full-res pixels (independent of per-frame Bayer/checkerboard jitter).
    ivec2 wgStepPx = ivec2(DIFFUSE_MODE == 2 ? 8 : 16, DIFFUSE_MODE == 0 ? 16 : 8);
    ivec2 wgOriginPx = ivec2(gl_WorkGroupID.xy) * wgStepPx;
    ivec2 maxTile = ivec2(NEE_TILE_GRID_X - 1, NEE_TILE_GRID_Y - 1);
    ivec2 currTile = clamp(wgOriginPx >> shift, ivec2(0), maxTile);
    bool isSeedWg = all(equal(wgOriginPx & ivec2(mask), ivec2(0)));

    ivec2 prevTile = currTile;
    if (frameCounter > 0) {
        vec3 anchor = vec3(sAnchorX, sAnchorY, sAnchorZ);
        vec3 prevWorld = anchor + vec3(cameraPositionInt - previousCameraPositionInt)
                                + (cameraPositionFract - previousCameraPositionFract);
        vec4 prevClip = gbufferPreviousProjection * (gbufferPreviousModelView * vec4(prevWorld, 1.0));
        if (prevClip.w > 1e-4) {
            vec2 prevUV = prevClip.xy / prevClip.w * 0.5 + 0.5;
            if (all(greaterThanEqual(prevUV, vec2(0.0))) && all(lessThan(prevUV, vec2(1.0)))) {
                prevTile = clamp(ivec2(prevUV * vec2(res)) >> shift, ivec2(0), maxTile);
            }
        }
    }

    uint currBuf = neeActiveTileBuffer();
    uint prevBuf = currBuf ^ 1u;
    uint currBase = currBuf * NEE_TILE_SLOTS_TOTAL + uint(currTile.x + currTile.y * NEE_TILE_GRID_X) * NEE_TILE_K;
    uint prevBase = prevBuf * NEE_TILE_SLOTS_TOTAL + uint(prevTile.x + prevTile.y * NEE_TILE_GRID_X) * NEE_TILE_K;

    if (lane < NEE_TILE_K) {
        uvec2 slotVal = NEE_TILE(prevBase + lane);
        uint compactIdx = EMITTER_INVALID_INDEX;
        float wf = 0.0;
        if (slotVal.x != 0u && slotVal.y > 0u) {
            ivec3 lv = decodeWorldVoxelKey(slotVal.x);
            uint rawIdx;
            if (inVoxelBounds(lv) && findEmitter(lv, rawIdx)) {
                uint cIdx = lightList.lightToCompact[rawIdx];
                if (cIdx != EMITTER_INVALID_INDEX) {
                    compactIdx = cIdx;
                    wf = float(slotVal.y);
                    // Decay live entries once per tile into the current frame's feedback buffer.
                    if (isSeedWg) {
                        uint decayed = (slotVal.y * 3u) >> 2u;
                        if (decayed > 0u) recordTileFeedbackGlobal(currBase, slotVal.x, decayed);
                    }
                }
            }
        }
        sTileCompact[lane] = compactIdx;
        sTileW[lane] = wf;
    }

    if (lane == 0u) {
        ivec3 cMin, cMax;
        emitterCellBounds(vec3(sMinV), vec3(sMaxV), cMin, cMax);
        int n = 0;
        uint idWord = 0u;
        float sumCW = 0.0;
        vec3 pMinF = vec3(sMinV);
        vec3 pMaxF = vec3(sMaxV);
        // Ascending emitterCellId order for the inverse lookup above.
        for (int y = cMin.y; y <= cMax.y; ++y) {
            for (int z = cMin.z; z <= cMax.z; ++z) {
                for (int x = cMin.x; x <= cMax.x; ++x) {
                    uint id = emitterCellId(ivec3(x, y, z));
                    float cw = emitterCellWeight(id, ivec3(x, y, z), pMinF, pMaxF);
                    if (cw <= 0.0) continue;
                    sumCW += cw;
                    storeWorkgroupCellId(n, id, idWord);
                    sCellCdf[n] = sumCW;
                    n++;
                }
            }
        }
        sCellCount = n;
        sCellTotal = sumCW;
    }
    barrier();

    if (lane < NEE_TILE_K) sTileGridPdf[lane] = feedbackGridPdf(sTileCompact[lane]);
    if (lane == 0u) {
        float sumTW = 0.0;
        for (uint k = 0u; k < NEE_TILE_K; ++k) {
            sumTW += sTileW[k];
            sTileCdf[k] = sumTW;
        }
        sTileTotal = sumTW;
    }
    barrier();

    if (sCellTotal <= 0.0) return;

    if (isValid) {
        int bnSeq = diffuseNoiseIndex();
        float alpha = (sTileTotal > 0.0) ? NEE_FEEDBACK_ALPHA : 0.0;
        vec3 totalRad = vec3(0.0);

        for (int s = 0; s < NEE_AT_SAMPLES; ++s) {
            vec2 uPick = sampleEmitterBlueNoise(bnPx + ivec2(s * 31, 64 + s * 17), bnSeq + s * 53);
            vec2 uSurf = sampleEmitterBlueNoise(bnPx + ivec2(47 + s * 23, 29 + s * 41), bnSeq + 137 + s * 71);
            bool fromTile = (alpha > 0.0) && (uPick.x < alpha);
            float uRemapped = fromTile ? (uPick.x / alpha) : ((uPick.x - alpha) / max(1.0 - alpha, 1e-6));

            uint compactIdx;
            float pGrid = 0.0;
            if (fromTile) {
                uint tileSlot = sampleTileSlot(uRemapped);
                if (tileSlot == EMITTER_INVALID_INDEX) continue;
                compactIdx = sTileCompact[tileSlot];
                pGrid = sTileGridPdf[tileSlot];
            } else {
                compactIdx = sampleWorkgroupGridLight(uRemapped, uPick.y, pGrid);
            }
            if (compactIdx == EMITTER_INVALID_INDEX) continue;

            float cFlux, cReach;
            vec4 cPack = unpackCompactLight(lightList.compactLights[compactIdx], cFlux, cReach);
            vec3 cDelta = cPack.xyz - vPos;
            if (cFlux <= 0.0 || localLightWindow(dot(cDelta, cDelta), cReach) <= 0.0) continue;
            if (dot(floor(cPack.xyz) + 0.5 - vPos, shadeNormal) + emitterHorizonExtent(shadeNormal) <= 0.0) continue;

            float pTile = (alpha > 0.0) ? evalTilePdf(compactIdx) : 0.0;
            float pCombined = alpha * pTile + (1.0 - alpha) * pGrid;
            if (pCombined <= 1e-8) continue;

            uint rawIdx = lightList.compactRawIdx[compactIdx];
            ivec3 voxel = ivec3(floor(cPack.xyz));
            vec3 neeDir;
            bool isMat;
            float contribLuma;
            vec3 sampleRad = evaluateChosenEmitter(rawIdx, voxel, vPos, shadeNormal, 1.0 / pCombined,
                                                   uSurf, neeDir, isMat, contribLuma);
            if (any(isnan(sampleRad)) || any(isinf(sampleRad)) || maxOf(sampleRad) <= 1e-5) continue;
            totalRad += sampleRad;
            if (contribLuma > 1e-4 && writesFeedback()) {
                uint fw = clamp(uint(min(contribLuma, 8.0) * 4096.0 + 1.0), 1u, 65535u);
                recordTileFeedbackGlobal(currBase, encodeWorldVoxelKey(voxel), fw);
            }
        }

        totalRad *= (1.0 / float(NEE_AT_SAMPLES));
        if (maxOf(totalRad) > 1e-5) {
            vec4 prev = imageLoad(colorimg3, px);
            imageStore(colorimg3, px, vec4(min(prev.rgb + min(totalRad, vec3(16.0)), vec3(24.0)), prev.a));
        }
    }
}
