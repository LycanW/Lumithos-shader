#ifndef LUMI_TERRAIN_FOG_GLSL
#define LUMI_TERRAIN_FOG_GLSL

#include "/lib/environment/AirPath.glsl"

#ifdef LUMI_AIR_PATH
// The small-optical-depth form preserves window and tree shafts in short cells.
vec3 airIntegral(vec3 sigma, float lengthBlocks, vec3 T) {
    vec3 tau = sigma * lengthBlocks;
    return mix((1.0 - T) / max(sigma, vec3(1e-12)),
               vec3(lengthBlocks) * (1.0 - tau * (0.5 - tau * (1.0 / 6.0))),
               lessThan(tau, vec3(0.01)));
}

// Native sections are clipped separately in XZ and Y. A distant terrain
// renderer continues the ground outside the native column.
float terrainEdge(vec3 ray, float distanceBlocks) {
    #ifdef AERIAL_PERSPECTIVE
        float limit = terrainCoverage();
        float axis = length(ray.xz);
        #ifndef LOD_MOD_ACTIVE
            axis = max(axis, abs(ray.y));
        #endif
        float width = clamp(limit * 0.15, 10.0, 56.0);
        return smoothstep(limit - width, limit, distanceBlocks * axis);
    #else
        return 0.0;
    #endif
}

uniform sampler2D taaHistTex;
uniform sampler2D diffuseWorkTex;
#ifndef READ_AIR_END_IMAGE
uniform sampler2D scratchTex;
#endif

vec4 readAirPrefix(ivec2 px, int index) {
    if (index == 0) return vec4(0.0);
    if (index < 5) return texelFetch(diffuseWorkTex, airPrefixCoord(px, index - 1), 0);
    #ifndef TAA_ENABLED
        if (index < airIntervals) return texelFetch(taaHistTex, airKnotCoord(px, airIntervals + index - 5), 0);
    #endif
    #ifdef READ_AIR_END_IMAGE
        return imageLoad(scratchImg, airEndCoord(px));
    #else
        return texelFetch(scratchTex, airEndCoord(px), 0);
    #endif
}

// The two endpoints define a homogeneous segment. Interpolate optical
// depth linearly and radiance by the fraction of the extinction integral.
vec3 airFraction(float u, vec3 tau) {
    vec3 f = vec3(u) + u * (1.0 - u) * tau * (0.5 + (1.0 - 2.0 * u) * tau * (1.0 / 12.0));
    if (maxOf(tau) < 0.075) return f;
    return (1.0 - exp(-tau * u)) / max(1.0 - exp(-tau), vec3(1e-12));
}

vec4 sampleAirPrefix(ivec2 px, float d, float span, vec3 extinction) {
    if (d >= span) return abs(readAirPrefix(px, airIntervals));
    float u = (sqrt(0.0625 + 3.0 * d / span) - 0.25) * (1.0 / 1.5);
    int cell = min(int(u * float(airSteps)), airSteps - 1);
    int group = cell / 2;
    int first = group * 2;
    int last = first + 2;
    float start = airBoundary(span, first);
    float end = airBoundary(span, last);
    vec4 a = abs(readAirPrefix(px, group));
    vec4 b = readAirPrefix(px, group + 1);
    if (any(lessThan(b, vec4(0.0)))) {
        vec4 mid = texelFetch(taaHistTex, airKnotCoord(px, group), 0);
        float m = airBoundary(span, first + 1);
        if (cell == first) {
            b = mid;
            end = m;
        } else {
            a = mid;
            b = -b;
            start = m;
        }
    }
    float f = saturate((d - start) / (end - start));
    vec3 tau = extinction * (end - start) + (b.a - a.a);
    return vec4(mix(a.rgb, b.rgb, airFraction(f, tau)), mix(a.a, b.a, f));
}

// Sky and the opaque background end on the last stored knot. Water and
// fragments in front of it query the prefix at their own depth.
AirPath airToDepth(ivec2 px, float distanceBlocks, bool sky, vec4 cloud, bool atEnd) {
    vec2 uv = (vec2(px) + 0.5) * texelSize();
    vec3 viewRay = normalize(screenToView(vec3(uv, 0.5)));
    vec3 dir = normalize(mat3(gbufferModelViewInverse) * viewRay);
    vec3 extinction = airExtinction();
    float pathLength = sky ? airNearLimit : distanceBlocks;
    float edge = sky ? 0.0 : terrainEdge(dir, pathLength);
    float span = atEnd ? min(airNearLimit, pathLength) : airSpan(px, -viewRay.z);
    float nearLength = min(pathLength, span);
    vec4 prefix = atEnd ? abs(readAirPrefix(px, airIntervals)) : sampleAirPrefix(px, nearLength, span, extinction);
    float mistDepth = prefix.a;
    AirPath path = AirPath(exp(-extinction * nearLength - mistDepth), prefix.rgb);
    // All local surfaces, particles and weather see the same prefix. Only
    // sky, clouds, terrain fade and the far tail need the clear solution.
    if (pathLength <= span && !sky && edge == 0.0 && cloud.a == 1.0) return path;
    float skyAccess = smoothstep(0.0, 1.0, smoothedEyeLightmap().y);
    AirSource base = airSource(dir, getShadowLightDir(), skyAccess);
    // Beyond the finite shadow and valley field the same atmosphere continues.
    float tail = pathLength - nearLength;
    vec3 source = base.direct + base.ambient;
    if (tail > 0.0) {
        vec3 tailT = exp(-base.extinction * tail);
        path.L += path.T * airIntegral(base.extinction, tail, tailT) * source;
        path.T *= tailT;
    }

    if (sky || edge > 0.0 || cloud.a < 1.0) {
        // The sky already contains the clear segment. Replace that prefix
        // once, retaining the radiance behind it, including clouds on sky rays.
        vec3 clearT = exp(-base.extinction * pathLength);
        vec3 clearL = source * airIntegral(base.extinction, pathLength, clearT);
        float relT = exp(-mistDepth);
        vec3 delta = path.L - relT * clearL;
        if (sky) {
            return AirPath(vec3(relT), delta);
        }
        if (edge > 0.0) {
            // Keep distant silhouettes free of occluded discs and clouds.
            vec3 boundary = relT * diffuseAtmosphere(dir) + delta;
            path.T *= 1.0 - edge;
            path.L = mix(path.L, boundary, edge);
        }
        path.L = path.L * cloud.a + relT * cloud.rgb + (1.0 - cloud.a) * delta;
        path.T *= cloud.a;
    }
    return path;
}

#endif

#endif
