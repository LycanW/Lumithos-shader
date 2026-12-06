#ifndef LIB_TRANSLUCENT_SSR_GLSL
#define LIB_TRANSLUCENT_SSR_GLSL
#include "/lib/SpecularTrace.glsl"
#include "/lib/DistantDepth.glsl"

uniform sampler2D prevGuideTex;
layout(rgba16f) uniform readonly image2D colorimg0;

vec3 reflectionScreenPosition(vec3 view) {
    vec3 screen = viewToScreen(view);
    #ifdef DISTANT_HORIZONS
        screen.z = extendedDepth(-view.z);
    #endif
    return screen;
}

float reflectionSceneDepth(ivec2 px) {
    #ifdef DISTANT_HORIZONS
        // The opaque resolve picked the visible vanilla or LOD surface.
        // Its guide stores linear view Z, zero for sky, and a negative hand tag.
        float z = texelFetch(prevGuideTex, px + prevGuideOffset(frameCounter), 0).w;
        if (z <= 0.0) return z < 0.0 ? 0.0 : 1.0;
        return extendedDepth(z);
    #else
        return texelFetch(depthtex1, px, 0).r;
    #endif
}

// Refine a front-to-back depth crossing and check the 3D surface before
// accepting radiance from the lit scene. Callers supply the off-screen fallback.
float traceTranslucentSSR(vec3 viewPos, vec3 viewR, float dither, out vec3 hitCol) {
    hitCol = vec3(0.0);
    float farZ = far;
    #ifdef DISTANT_HORIZONS
        farZ = max(farZ, dhFarPlane);
    #endif
    float maxT = 2.0 * farZ;
    if (viewR.z > 1e-5) maxT = min(maxT, (-near * 1.01 - viewPos.z) / viewR.z);
    if (viewR.z < -1e-5) maxT = min(maxT, (-farZ - viewPos.z) / viewR.z);
    if (maxT <= 0.1) return 0.0;

    vec3 s0 = reflectionScreenPosition(viewPos);
    if (any(lessThan(s0.xy, vec2(0.0))) || any(greaterThanEqual(s0.xy, vec2(1.0)))) return 0.0;
    vec3 delta = reflectionScreenPosition(viewPos + viewR * maxT) - s0;
    vec2 toEdge = mix(s0.xy, 1.0 - s0.xy, greaterThan(delta.xy, vec2(0.0)));
    vec2 edgeT = toEdge / max(abs(delta.xy), vec2(1e-8));
    delta *= min(1.0, min(edgeT.x, edgeT.y));

    const int steps = 28;
    vec3 stepV = delta / float(steps);
    vec2 res = screenSize();
    ivec2 maxPx = ivec2(res) - 1;
    vec3 prevP = s0;
    float prevRayZ = -viewPos.z;
    for (int i = 0; i < steps; ++i) {
        float stepIndex = (i == steps - 1) ? float(steps) : float(i) + 0.5 + 0.5 * dither;
        vec3 p = s0 + stepV * stepIndex;
        if (any(lessThan(p.xy, vec2(0.0))) || any(greaterThanEqual(p.xy, vec2(1.0))) || p.z <= 0.0 || p.z >= 1.0) return 0.0;
        float sd = reflectionSceneDepth(clamp(ivec2(p.xy * res), ivec2(0), maxPx));
        float rayZ = sceneViewDepth(p.z);
        // Exclude sky and the ultra-near hand depth slab.
        if (sd < 0.56 || sceneSkyDepth(sd) || p.z <= sd) {
            prevP = p;
            prevRayZ = rayZ;
            continue;
        }
        float sceneZ = sceneViewDepth(sd);
        float diff = rayZ - sceneZ;
        float bracket = max(0.10, abs(rayZ - prevRayZ) * 1.15);
        if (prevRayZ <= sceneZ + 0.03 && diff > 0.0 && diff < bracket) {
            vec3 a = prevP, b = p;
            for (int k = 0; k < 6; ++k) {
                vec3 m = 0.5 * (a + b);
                float md = reflectionSceneDepth(clamp(ivec2(m.xy * res), ivec2(0), maxPx));
                if (!sceneSkyDepth(md) && m.z > md) b = m; else a = m;
            }
            ivec2 bpx = clamp(ivec2(b.xy * res), ivec2(0), maxPx);
            float bd = reflectionSceneDepth(bpx);
            if (bd >= 0.56 && !sceneSkyDepth(bd)) {
                vec3 rayView = screenToSceneView(b.xy, b.z);
                vec3 hitView = screenToSceneView(b.xy, bd);
                vec4 guide = texelFetch(prevGuideTex, bpx + prevGuideOffset(frameCounter), 0);
                #ifdef DISTANT_HORIZONS
                    vec3 hitViewN = mat3(gbufferModelView) * unpackNormal16(uint(guide.x) & 65535u);
                #else
                    ivec2 rx = clamp(bpx + ivec2(bpx.x < maxPx.x ? 1 : -1, 0), ivec2(0), maxPx);
                    ivec2 ry = clamp(bpx + ivec2(0, bpx.y < maxPx.y ? 1 : -1), ivec2(0), maxPx);
                    vec3 vx = screenToView(vec3((vec2(rx) + 0.5) * texelSize(), texelFetch(depthtex1, rx, 0).r));
                    vec3 vy = screenToView(vec3((vec2(ry) + 0.5) * texelSize(), texelFetch(depthtex1, ry, 0).r));
                    vec3 raw = cross(vx - hitView, vy - hitView);
                    vec3 hitViewN = length(raw) > 1e-6 ? normalize(raw) : normalize(-hitView);
                #endif
                if (dot(hitViewN, -hitView) < 0.0) hitViewN = -hitViewN;
                vec3 toHit = hitView - viewPos;
                float d = length(toHit);
                float planeError = abs(dot(rayView - hitView, hitViewN));
                if (dot(hitViewN, viewR) < -0.02 && planeError <= max(0.025, 0.006 * -hitView.z) &&
                    d > 0.08 && dot(toHit / max(d, 1e-5), viewR) > 0.985) {
                    #if SPECULAR_BOUNCES > 1
                        bool directional = guide.z < SPECULAR_ROUGH_CUTOFF || (uint(guide.x) & 65536u) != 0u;
                    #else
                        bool directional = usesMirrorDirection(guide.z);
                    #endif
                    if (guide.w > 0.0 && directional) {
                        vec3 hitWorld = viewToWorld(hitView - hitViewN * 0.004);
                        if (hasReflectionVoxel(ivec3(floor(worldToVoxelPos(hitWorld))))) return 0.0;
                    }
                    if (beyondEmitterRange(d) && texelFetch(colortex5, bpx, 0).a > 0.0) return 0.0;
                    hitCol = max(imageLoad(colorimg0, bpx).rgb, vec3(0.0));
                    if (!any(isnan(hitCol)) && !any(isinf(hitCol))) {
                        vec2 edge = min(b.xy, 1.0 - b.xy);
                        return smoothstep(0.0, 0.03, min(edge.x, edge.y));
                    }
                }
            }
        }
        prevP = p;
        prevRayZ = rayZ;
    }
    return 0.0;
}
#endif
