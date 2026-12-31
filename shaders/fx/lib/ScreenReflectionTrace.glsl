#ifndef LIB_SCREEN_REFLECTION_TRACE_GLSL
#define LIB_SCREEN_REFLECTION_TRACE_GLSL

#include "/lib/history/GuideLayout.glsl"
#include "/lib/frame/Projection.glsl"

#include "/lib/compat/DistantDepth.glsl"

// Current-frame depth pyramid for water and other translucent reflectors.
uniform sampler2D prevGuideTex;
uniform sampler2D lightGuideTex;

struct ScreenReflectionHit {
    ivec2 pixel;
    float distance;
    float thickness;
    float error;
};

// The guide stores positive view depth, not distance along the ray.
vec3 screenGuideViewPosition(vec4 guide, vec3 eyeRay) {
    return eyeRay * (guide.w / -eyeRay.z);
}

vec3 screenGuideViewNormal(float encoded, vec3 eyeRay) {
    vec3 normal = mat3(gbufferModelView) * lumiUnpackNormal16(uint(encoded) & 65535u);
    return dot(normal, eyeRay) > 0.0 ? -normal : normal;
}

float screenPlaneOffset(vec3 point, vec3 surface, vec3 normal) {
    return dot(point - surface, normal);
}

// The current-frame pyramid accepts samples on the tolerance boundary.
bool screenDepthMatches(float depth, float error, float tolerance) {
    return !(depth <= 0.0 || error > tolerance);
}

bool screenNormalMatches(float agreement, float tolerance) {
    return !(agreement < tolerance);
}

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

ScreenReflectionHit traceScreenPyramid(vec3 viewPos, vec3 viewR, ivec2 originPx,
                                      float minDist, bool reciprocalBounds) {
    ScreenReflectionHit hit = ScreenReflectionHit(ivec2(-1), 0.0, 0.0, 1.0);
    vec2 res = screenSize();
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
    float t = max(0.0, maxOf(entry));
    float limit = min(span, minOf(exit));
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

    for (int i = 0; i < budget; ++i) {
        if (!(t < limit)) break;
        ivec2 px = clamp(samplePixel, ivec2(0), lastPx);
        ivec2 cell = (px >> level) << level;
        vec2 boundary = vec2(cell) + forward * float(1 << level);
        vec2 crossing = (boundary - start) * invStep;
        float nextT = min(limit, minOf(crossing));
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
                vec3 surface = screenGuideViewPosition(guide, eyeRay);
                vec3 N = screenGuideViewNormal(guide.x, eyeRay);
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
                            vec3 adjN = screenGuideViewNormal(adjacent.x, point);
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
    }
    hit.pixel = hitPx;
    hit.error = bestError;
    hit.thickness = hitThickness;
    return hit;
}

#endif
