#ifndef LIB_SCREEN_REFLECTION_TRACE_GLSL
#define LIB_SCREEN_REFLECTION_TRACE_GLSL

#include "/fx/lib/DistantDepth.glsl"

uniform sampler2D prevGuideTex;

struct ScreenReflectionHit {
    ivec2 pixel;
    float distance;
    float thickness;
    float error;
    vec2 previousUv;
    ivec3 voxel;
};

float screenPlaneOffset(vec3 point, vec3 surface, vec3 normal) {
    return dot(point - surface, normal);
}

// The current-frame pyramid accepts samples on the tolerance boundary.
// Matches to a previous-frame guide use strict depth and normal tolerances.
bool screenDepthMatches(float depth, float error, float tolerance) {
    #ifdef LUMI_SSR_SAMPLE_DEPTH
        return depth > 0.0 && error < tolerance;
    #else
        return !(depth <= 0.0 || error > tolerance);
    #endif
}

bool screenNormalMatches(float agreement, float tolerance) {
    #ifdef LUMI_SSR_SAMPLE_DEPTH
        return agreement > tolerance;
    #else
        return !(agreement < tolerance);
    #endif
}

#ifdef LUMI_SSR_SAMPLE_DEPTH
#include "/fx/lib/Reprojection.glsl"
#else
uniform sampler2D lightGuideTex;

// Inverse view depth is affine along the projected ray.
bool overlapsScreenDepth(float invA, float invB, vec2 bounds, float thickness) {
    float invFar = min(invA, invB);
    float invNear = max(invA, invB);
    float slabNear = bounds.x - thickness;
    float slabFar = bounds.y + thickness;
    float nearProduct = invNear * slabFar;
    float farProduct = invFar * slabNear;
    const float epsilon = 0.000002;
    if (invFar > 0.0) {
        if (nearProduct < 1.0 - epsilon || farProduct > 1.0 + epsilon) return false;
        if (nearProduct > 1.0 + epsilon && farProduct < 1.0 - epsilon) return true;
    }
    float z0 = 1.0 / invA;
    float z1 = 1.0 / invB;
    return min(z0, z1) <= slabFar && max(z0, z1) >= slabNear;
}
#endif

// Each depth source walks the projected ray front to back. The caller applies
// its own lighting and fallback policy after the depth and plane checks.
ScreenReflectionHit traceScreenReflection(vec3 viewPos, vec3 viewDir, vec3 worldDir, ivec2 originPx,
                                          float minDist, bool reciprocalBounds, int depthSamples, float dither) {
    ScreenReflectionHit hit = ScreenReflectionHit(ivec2(-1), 0.0, 0.0, 1.0, vec2(-1.0), ivec3(-1));
    vec2 res = screenSize();
    #ifdef LUMI_SSR_SAMPLE_DEPTH
    if (viewDir.z > 0.92) return hit; // pointing back toward camera

    vec4 clipOrigin = gbufferProjection * vec4(viewPos, 1.0);
    if (clipOrigin.w <= 0.0) return hit;
    vec4 clipDir = gbufferProjection * vec4(viewDir, 0.0);
    vec3 ndc = clipOrigin.xyz / clipOrigin.w;
    vec3 rayDelta = clipDir.xyz - ndc * clipDir.w;
    #ifdef TAA_ENABLED
        ndc.xy += currentTaaJitterNdc();
    #endif
    vec3 rayStart = ndc * 0.5 + 0.5;

    // The projected ray exits at the first screen edge or near/far depth plane.
    vec3 toEdge = mix(rayStart, 1.0 - rayStart, greaterThan(rayDelta, vec3(0.0)));
    vec3 exitT = mix(vec3(1e20), toEdge / max(abs(rayDelta), vec3(1e-20)), notEqual(rayDelta, vec3(0.0)));
    rayDelta *= max(0.0, minOf(exitT));
    if (max(abs(rayDelta.x), abs(rayDelta.y)) < 0.002) return hit;

    float tapSpan = float(depthSamples) + max(dither - 0.5, 0.0) + 0.001;
    vec3 rayStep = rayDelta / tapSpan;
    ivec2 maxPx = ivec2(res) - 1;

    vec3 prevP = rayStart;
    float prevRayZ = -viewPos.z;
    int budget = depthSamples;
    #else
    vec3 viewR = viewDir;
    float farZ = far;
    #ifdef LOD_MOD_ACTIVE
        farZ = max(farZ, lodFarPlane());
    #endif
    float maxDist = 2.0 * farZ;
    if (viewR.z > 1e-5) maxDist = min(maxDist, (-near * 1.01 - viewPos.z) / viewR.z);
    if (viewR.z < -1e-5) maxDist = min(maxDist, (-farZ - viewPos.z) / viewR.z);
    if (maxDist <= max(minDist, 0.03) || -viewPos.z <= 0.0) return hit;

    vec3 endView = viewPos + viewR * maxDist;
    vec2 start = viewToScreen(viewPos).xy * res;
    vec2 delta = viewToScreen(endView).xy * res - start;
    float span = max(1.0, max(abs(delta.x), abs(delta.y)));
    vec2 stepPx = delta / span;
    vec2 forward = vec2(greaterThanEqual(stepPx, vec2(0.0)));
    vec2 invStep = (2.0 * forward - 1.0) / max(abs(stepPx), vec2(1e-12));
    vec2 entry = (mix(res, vec2(0.0), forward) - start) * invStep;
    vec2 exit = (forward * res - start) * invStep;
    float t = max(0.0, max(entry.x, entry.y));
    float limit = min(span, min(exit.x, exit.y));
    float invZ0 = 1.0 / -viewPos.z;
    float invZ1 = 1.0 / -endView.z;
    float invZSlope = (invZ1 - invZ0) / span;
    float travelSlope = maxDist * invZ1 / span;
    float cone = max(2.0 / (res.x * abs(gbufferProjection[0][0])), 2.0 / (res.y * abs(gbufferProjection[1][1])));
    ivec2 lastPx = ivec2(res) - 1;
    ivec2 guideOffset = prevGuideOffset(frameCounter);
    vec2 boundaryBias = sign(stepPx) * max(vec2(0.0005), 2e-7 * res);
    ivec2 samplePixel = ivec2(floor(start + stepPx * t + boundaryBias));
    int level = 4;
    float bestError = 1.0;
    ivec2 hitPx = ivec2(0);
    float hitThickness = 0.0;
    const int budget = 256;
    #endif

    for (int i = 0; i < budget; ++i) {
        #ifdef LUMI_SSR_SAMPLE_DEPTH
        vec3 p = rayStart + rayStep * (float(i) + dither + 0.5);
        if (any(lessThan(p.xy, vec2(0.0))) || any(greaterThanEqual(p.xy, vec2(1.0))) || p.z <= 0.0 || p.z >= 1.0) {
            return hit;
        }
        ivec2 px = clamp(ivec2(p.xy * res), ivec2(0), maxPx);
        float sceneDepth = texelFetch(depthtex1, px, 0).r;
        float rayLinZ = linearizeDepth(p.z);

        // Fast monotonic NDC early-out before any crossing checks.
        if (sceneDepth >= 0.999999 || p.z <= sceneDepth) {
            prevP = p;
            prevRayZ = rayLinZ;
            continue;
        }

        // Never let the first-person hand or held item act as a world reflector/occluder.
        uint w1 = texelFetch(colortex1, px, 0).g;
        if (((w1 >> 24u) & 1u) != 0u) {
            prevP = p;
            prevRayZ = rayLinZ;
            continue;
        }

        float sceneLinZ = linearizeDepth(sceneDepth);
        float stepDZ = rayLinZ - prevRayZ;
        float diffZ  = rayLinZ - sceneLinZ;
        // Step-bracket crossing test only (zero artificial surface thickness!).
        float stepBracket = max(0.10, abs(stepDZ) * 1.15);

        if (prevRayZ <= sceneLinZ + 0.03 && diffZ > 0.0 && diffZ < stepBracket) {
            vec3 a = prevP;
            vec3 b = p;
            for (int k = 0; k < 6; ++k) {
                vec3 m = 0.5 * (a + b);
                ivec2 mpx = clamp(ivec2(m.xy * res), ivec2(0), maxPx);
                float md = texelFetch(depthtex1, mpx, 0).r;
                if (md < 0.999999 && m.z > md) b = m; else a = m;
            }

            ivec2 bpx = clamp(ivec2(b.xy * res), ivec2(0), maxPx);
            float bd = texelFetch(depthtex1, bpx, 0).r;
            uint bw1 = texelFetch(colortex1, bpx, 0).g;
            if (bd < 0.999999 && (((bw1 >> 24u) & 1u) == 0u)) {
                vec3 hitGeoN, hitShadeN;
                readGBufferNormals(bpx, hitGeoN, hitShadeN);
                if (dot(hitGeoN, worldDir) < -0.02) {
                    vec3 bRayView = screenToView(b);
                    vec3 bHitView = screenToView(vec3(b.xy, bd));
                    vec3 hitViewGeoN = normalize(mat3(gbufferModelView) * hitGeoN);
                    float planeDist = abs(screenPlaneOffset(bRayView, bHitView, hitViewGeoN));
                    float planeTol  = max(0.025, 0.006 * (-bHitView.z));

                    // Require the sampled surface point to lie on the reflected ray.
                    if (planeDist <= planeTol) {
                        vec3 toHit = bHitView - viewPos;
                        float d = length(toHit);
                        if (d >= minDist && dot(toHit / max(d, 1e-5), viewDir) > 0.985) {
                            vec3 hitWorld = viewToWorld(bHitView);
                            vec2 puv = reprojectScreenUV(b.xy, hitWorld);
                            if (all(greaterThanEqual(puv, vec2(0.002))) && all(lessThan(puv, vec2(0.998)))) {
                                ivec2 prevPx = clamp(ivec2(puv * res), ivec2(0), maxPx);
                                vec4 pg = texelFetch(prevGuideTex, prevPx + prevGuideOffset(frameCounter - 1), 0);
                                float expectedPrevZ = -(gbufferPreviousModelView * vec4(hitWorld + cameraVelocity, 1.0)).z;
                                if (screenDepthMatches(pg.w, abs(expectedPrevZ - pg.w), max(0.15, 0.08 * max(expectedPrevZ, 0.1)))) {
                                    vec3 pGeoN = unpackNormal16(uint(round(pg.x)));
                                    if (screenNormalMatches(dot(hitGeoN, pGeoN), 0.85)) {
                                        hit.previousUv = puv;
                                        hit.distance = d;
                                        hit.voxel = ivec3(floor(worldToVoxelPos(hitWorld - hitGeoN * 0.004)));
                                        hit.pixel = bpx;
                                        hit.error = 0.0;
                                        return hit;
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        prevP = p;
        prevRayZ = rayLinZ;
        #else
        if (!(t < limit)) break;
        ivec2 px = clamp(samplePixel, ivec2(0), lastPx);
        ivec2 cell = (px >> level) << level;
        vec2 boundary = vec2(cell) + forward * float(1 << level);
        vec2 crossing = (boundary - start) * invStep;
        float nextT = min(limit, min(crossing.x, crossing.y));
        float lo = max(0.0, t - 1.0);
        float hi = min(limit, nextT + 1.0);
        float invLo = invZ0 + invZSlope * lo;
        float invHi = invZ0 + invZSlope * hi;
        vec2 bounds;
        vec4 guide;
        if (level == 0) {
            guide = texelFetch(prevGuideTex, px + guideOffset, 0);
            bounds = guide.ww;
        } else {
            vec4 tile = texelFetch(lightGuideTex, cell >> 2, 0);
            bounds = level == 4 ? tile.zw : tile.xy;
        }
        float thickness = clamp(0.035 + bounds.y * cone * 1.5, 0.035, 1.5);
        float z0 = 1.0 / invLo;
        float z1 = 1.0 / invHi;
        if (bounds.y > 0.0 && (reciprocalBounds
                ? overlapsScreenDepth(invLo, invHi, bounds, thickness)
                : (min(z0, z1) <= bounds.y + thickness && max(z0, z1) >= bounds.x - thickness))) {
            if (level > 0) {
                level -= 2;
                continue;
            }
            if (px != originPx) {
                vec3 eyeRay = screenToView(vec3((vec2(px) + 0.5) / res, 0.5));
                vec3 surface = eyeRay * (guide.w / -eyeRay.z);
                vec3 N = mat3(gbufferModelView) * unpackNormal16(uint(guide.x) & 65535u);
                if (dot(N, eyeRay) > 0.0) N = -N;
                float facing = -dot(N, viewR);
                float first = max(minDist, travelSlope * lo * z0);
                float last = travelSlope * hi * z1;
                if (facing > 1e-4 && last >= first) {
                    float plane = screenPlaneOffset(viewPos, surface, N);
                    float dist = clamp(plane / facing, first, last);
                    float error = abs(plane - dist * facing) / thickness;
                    if (error < bestError) {
                        vec3 point = viewPos + viewR * dist;
                        vec2 pos = viewToScreen(point).xy * res;
                        ivec2 projected = clamp(ivec2(floor(pos)), ivec2(0), lastPx);
                        float maxDepthGap = max(0.35, thickness * 3.0);
                        if (abs(guide.w + point.z) > maxDepthGap) {
                            error = 1.0;
                        } else if (projected != px) {
                            vec4 adjacent = texelFetch(prevGuideTex, projected + guideOffset, 0);
                            vec3 adjN = mat3(gbufferModelView) * unpackNormal16(uint(adjacent.x) & 65535u);
                            if (dot(adjN, point) > 0.0) adjN = -adjN;
                            float depthGap = abs(adjacent.w + point.z);
                            float planeGap = depthGap * abs(dot(adjN, point / -point.z));
                            // Extrapolate into a neighbor only when it lies on the same surface plane.
                            if (!screenDepthMatches(adjacent.w, depthGap, maxDepthGap) ||
                                !screenNormalMatches(dot(adjN, N), 0.85) || planeGap > thickness)
                                error = 1.0;
                            else
                                error = max(error, 0.01);
                        }
                        if (error < bestError) {
                            bestError = error;
                            hitPx = px;
                            hit.distance = dist;
                            hitThickness = thickness;
                            if (error <= 0.0001) break;
                            if (error <= 0.65) limit = min(limit, nextT + 2.0);
                        }
                    }
                }
            }
        }
        t = nextT;
        samplePixel = ivec2(floor(start + stepPx * t + boundaryBias));
        ivec2 changed = samplePixel ^ px;
        int boundaryBits = changed.x | changed.y;
        if (boundaryBits >= 16) level = 4;
        else if (boundaryBits >= 4) level = max(level, 2);
        #endif
    }
    #ifndef LUMI_SSR_SAMPLE_DEPTH
        hit.pixel = hitPx;
        hit.error = bestError;
        hit.thickness = hitThickness;
    #endif
    return hit;
}

#ifdef LUMI_SSR_SAMPLE_DEPTH
bool screenSpaceTrace(vec3 viewOrigin, vec3 worldDir, int steps, float dither, float minWorldDist,
                      out vec2 prevHitUV, out float hitDist, out ivec3 hitVoxel, out ivec2 hitPixel) {
    vec3 viewDir = normalize(mat3(gbufferModelView) * worldDir);
    ScreenReflectionHit hit = traceScreenReflection(viewOrigin, viewDir, worldDir, ivec2(-1),
                                                   minWorldDist, false, steps, dither);
    prevHitUV = hit.previousUv;
    hitDist = hit.distance;
    hitVoxel = hit.voxel;
    hitPixel = hit.pixel;
    return prevHitUV.x >= 0.0;
}

bool screenSpaceTrace(vec3 viewOrigin, vec3 worldDir, int steps, float dither, float minWorldDist,
                      out vec2 prevHitUV, out float hitDist, out ivec3 hitVoxel) {
    ivec2 unusedPixel;
    return screenSpaceTrace(viewOrigin, worldDir, steps, dither, minWorldDist, prevHitUV, hitDist, hitVoxel, unusedPixel);
}
#else
ScreenReflectionHit traceScreenPyramid(vec3 viewPos, vec3 viewDir, ivec2 originPixel,
                                      float minDist, bool reciprocalBounds) {
    return traceScreenReflection(viewPos, viewDir, vec3(0.0), originPixel, minDist, reciprocalBounds, 0, 0.0);
}
#endif

#endif
