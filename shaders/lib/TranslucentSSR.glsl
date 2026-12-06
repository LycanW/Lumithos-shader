#ifndef LIB_TRANSLUCENT_SSR_GLSL
#define LIB_TRANSLUCENT_SSR_GLSL
#include "/lib/SpecularTrace.glsl"
#include "/lib/DistantDepth.glsl"

#if defined(SPECULAR_REFLECTIONS) && defined(SPECULAR_SSR)
uniform sampler2D prevGuideTex;
uniform sampler2D lightGuideTex;
layout(rgba16f) uniform readonly image2D colorimg0;

// Sample the lit opaque scene only on the hit surface. Hardware bilinear
// filtering across a tree/sky edge would paint bright sky onto the tree.
vec3 reflectionSurfaceColor(ivec2 px, vec2 pixelPos, vec4 hitGuide, float tolerance, ivec2 guideOffset, ivec2 lastPx, bool limitEmission) {
    vec2 offset = clamp(pixelPos - (vec2(px) + 0.5), vec2(-0.5), vec2(0.5));
    ivec2 side = ivec2(sign(offset));
    vec2 f = abs(offset);
    vec3 hitNormal = unpackNormal16(uint(hitGuide.x));
    vec3 center = imageLoad(colorimg0, px).rgb;
    vec3 color = center;
    for (int i = 1; i < 4; ++i) {
        ivec2 corner = ivec2(i & 1, i >> 1);
        ivec2 q = clamp(px + corner * side, ivec2(0), lastPx);
        vec4 other = texelFetch(prevGuideTex, q + guideOffset, 0);
        if (other.w <= 0.0 || abs(other.w - hitGuide.w) > tolerance) continue;
        if (dot(hitNormal, unpackNormal16(uint(other.x))) < 0.9) continue;
        if (limitEmission && texelFetch(colortex5, q, 0).a > 0.0) continue;
        vec2 w = mix(1.0 - f, f, vec2(corner));
        color += w.x * w.y * (imageLoad(colorimg0, q).rgb - center);
    }
    return max(color, vec3(0.0));
}

// Walk the projection of the ray in front-to-back order. Reciprocal view Z
// is affine in screen space, including for rays travelling towards the eye.
// deferred18 stores conservative 16x16 and 4x4 depth ranges for empty-space
// skipping; at a potential intersection we visit individual pixel intervals.
float traceTranslucentSSR(vec3 viewPos, vec3 viewR, bool voxelFallback, out vec3 hitCol) {
    hitCol = vec3(0.0);
    float farZ = far;
    #ifdef DISTANT_HORIZONS
        farZ = max(farZ, dhFarPlane);
    #endif
    float maxDist = 2.0 * farZ;
    if (viewR.z > 1e-5) maxDist = min(maxDist, (-near * 1.01 - viewPos.z) / viewR.z);
    if (viewR.z < -1e-5) maxDist = min(maxDist, (-farZ - viewPos.z) / viewR.z);
    if (maxDist <= 0.08 || -viewPos.z <= 0.0) return 0.0;

    vec2 res = screenSize();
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
    // Select the cell just after a boundary, also for negative directions.
    vec2 boundaryBias = sign(stepPx) * max(vec2(0.0005), 2e-7 * res);
    int level = 4;
    float bestError = 1.0;
    ivec2 hitPx = ivec2(0);
    float hitDist = 0.0;
    float hitThickness = 0.0;
    for (int visit = 0; visit < 256 && t < limit; ++visit) {
        ivec2 px = clamp(ivec2(floor(start + stepPx * t + boundaryBias)), ivec2(0), lastPx);
        ivec2 cell = (px >> level) << level;
        vec2 boundary = vec2(cell) + forward * float(1 << level);
        vec2 crossing = (boundary - start) * invStep;
        float nextT = min(limit, min(crossing.x, crossing.y));
        // A raster sample represents a footprint, not a watertight polygon.
        // Include one neighbouring pixel along the ray even at tile boundaries.
        float lo = max(0.0, t - 1.0);
        float hi = min(limit, nextT + 1.0);
        float z0 = 1.0 / (invZ0 + invZSlope * lo);
        float z1 = 1.0 / (invZ0 + invZSlope * hi);
        vec2 bounds;
        vec4 guide;
        if (level == 0) {
            guide = texelFetch(prevGuideTex, px + guideOffset, 0);
            bounds = guide.ww;
        } else {
            vec4 tile = texelFetch(lightGuideTex, cell >> 2, 0);
            bounds = level == 4 ? tile.zw : tile.xy;
        }
        // Limited to a pixel footprint, never the length of a coarse march
        // step. A foreground bank cannot become a wall extending to infinity.
        float thickness = clamp(0.035 + bounds.y * cone * 1.5, 0.035, 1.5);
        if (bounds.y > 0.0 && min(z0, z1) <= bounds.y + thickness && max(z0, z1) >= bounds.x - thickness) {
            if (level > 0) {
                level -= 2;
                continue;
            }
            vec3 eyeRay = screenToView(vec3((vec2(px) + 0.5) / res, 0.5));
            vec3 surface = eyeRay * (guide.w / -eyeRay.z);
            vec3 N = mat3(gbufferModelView) * unpackNormal16(uint(guide.x) & 65535u);
            if (dot(N, surface) > 0.0) N = -N;
            float facing = -dot(N, viewR);
            float first = max(0.08, travelSlope * lo * z0);
            float last = travelSlope * hi * z1;
            if (facing > 1e-4 && last >= first) {
                float plane = dot(viewPos - surface, N);
                float dist = clamp(plane / facing, first, last);
                float error = abs(plane - dist * facing) / thickness;
                if (error < bestError) {
                    vec3 point = viewPos + viewR * dist;
                    vec2 pos = viewToScreen(point).xy * res;
                    ivec2 projected = clamp(ivec2(floor(pos)), ivec2(0), lastPx);
                    if (projected != px) {
                        vec4 adjacent = texelFetch(prevGuideTex, projected + guideOffset, 0);
                        vec3 adjN = mat3(gbufferModelView) * unpackNormal16(uint(adjacent.x));
                        float depthGap = abs(adjacent.w + point.z);
                        float planeGap = depthGap * abs(dot(adjN, point / -point.z));
                        // Extrapolate across a sampled corner only. A sky/hand
                        // texel or an unrelated layer must keep its opening.
                        if (adjacent.w <= 0.0 || depthGap > 4.0 + thickness || planeGap > thickness)
                            error = 1.0;
                        else
                            error = max(error, 0.01);
                    }
                    if (error < bestError) {
                        bestError = error;
                        hitPx = px;
                        hitDist = dist;
                        hitThickness = thickness;
                        // Only a ray/plane intersection in its own pixel is
                        // final. A grazing contact at the end of an interval
                        // must not discard a stronger hit on the next riser.
                        if (error <= 0.0001) break;
                        if (error <= 0.65) limit = min(limit, nextT + 2.0);
                    }
                }
            }
        }
        t = nextT;
        ivec2 nextPx = ivec2(floor(start + stepPx * t + boundaryBias));
        ivec2 changed = nextPx ^ px;
        int boundaryBits = changed.x | changed.y;
        if (boundaryBits >= 16) level = 4;
        else if (boundaryBits >= 4) level = max(level, 2);
    }
    if (bestError >= 1.0) return 0.0;
    vec4 hitGuide = texelFetch(prevGuideTex, hitPx + guideOffset, 0);
    #if SPECULAR_BOUNCES > 1
        bool directional = hitGuide.z < SPECULAR_ROUGH_CUTOFF || (uint(hitGuide.x) & 65536u) != 0u;
    #else
        bool directional = usesMirrorDirection(hitGuide.z);
    #endif
    if (voxelFallback && directional) {
        vec3 eyeRay = screenToView(vec3((vec2(hitPx) + 0.5) / res, 0.5));
        vec3 surface = eyeRay * (hitGuide.w / -eyeRay.z);
        vec3 N = mat3(gbufferModelView) * unpackNormal16(uint(hitGuide.x));
        if (dot(N, surface) > 0.0) N = -N;
        vec3 hitWorld = viewToWorld(surface - N * 0.004);
        if (hasReflectionVoxel(ivec3(floor(worldToVoxelPos(hitWorld))))) return 0.0;
    }
    bool limitEmission = beyondEmitterRange(hitDist);
    if (limitEmission && texelFetch(colortex5, hitPx, 0).a > 0.0) return 0.0;
    vec2 uv = viewToScreen(viewPos + viewR * hitDist).xy;
    hitCol = reflectionSurfaceColor(hitPx, uv * res, hitGuide, hitThickness, guideOffset, lastPx, limitEmission);
    if (any(isnan(hitCol)) || any(isinf(hitCol))) {
        hitCol = vec3(0.0);
        return 0.0;
    }
    vec2 edge = min(uv, 1.0 - uv);
    return smoothstep(0.0, 0.025, min(edge.x, edge.y)) * (1.0 - smoothstep(0.65, 1.0, bestError));
}
#endif

vec3 waterReflectionSky(vec3 dir) {
    vec3 screenSky = vec3(0.0);
    float coverage = 0.0;
    #if defined(SPECULAR_REFLECTIONS) && defined(SPECULAR_SSR)
        // Sky is at infinity. Project its direction, not the last march
        // sample. Reuse the current sky/cloud render only on unobstructed taps.
        vec4 clip = gbufferProjection * vec4(mat3(gbufferModelView) * dir, 0.0);
        if (clip.w > 1e-5) {
            vec2 uv = 0.5 + 0.5 * (clip.xy / clip.w + currentTaaJitterNdc());
            vec2 res = screenSize();
            vec2 pos = uv * res - 0.5;
            ivec2 p = ivec2(floor(pos));
            if (all(greaterThanEqual(p, ivec2(0))) && all(lessThan(p + 1, ivec2(res)))) {
                vec2 edge = min(pos, res - 1.0 - pos);
                float edgeFade = smoothstep(0.0, 4.0, min(edge.x, edge.y));
                vec2 f = fract(pos);
                for (int i = 0; i < 4; ++i) {
                    ivec2 corner = ivec2(i & 1, i >> 1);
                    ivec2 q = p + corner;
                    if (texelFetch(prevGuideTex, q + prevGuideOffset(frameCounter), 0).w != 0.0) continue;
                    vec2 w = mix(1.0 - f, f, vec2(corner));
                    float weight = edgeFade * w.x * w.y;
                    screenSky += weight * texelFetch(colortex5, q, 0).rgb;
                    coverage += weight;
                }
                if (coverage >= 0.99999) return screenSky;
            }
        }
    #endif
    return screenSky + (1.0 - coverage) * evalSky(dir, true);
}
#endif
