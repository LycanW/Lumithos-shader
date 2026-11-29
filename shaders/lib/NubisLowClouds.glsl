#ifndef LIB_NUBIS_LOW_CLOUDS_GLSL
#define LIB_NUBIS_LOW_CLOUDS_GLSL

#include "/lib/NubisLowPreset.glsl"

uniform sampler2D nubisVerticalLut;

const float nubisPlanetGroundY = ATMO_SEA_LEVEL_Y - ATMO_SEA_LEVEL_KM / ATMO_KM_PER_BLOCK;
const float nubisRadiusAtWorldZero = ATMO_BOTTOM_R / ATMO_KM_PER_BLOCK - nubisPlanetGroundY;
const float nubisTraceDistance = 80000.0;
const float nubisShadowExtent = 4096.0;
// Beer–Lambert extinction per meter at unit cloud density.
const float nubisExtinction = 0.012;
const float nubisScatterMinT = 0.009;
const float nubisTraceMinT = 1e-5;
const vec2 nubisAltitudes = vec2(nubisBaseHeight, nubisBaseHeight + nubisMaxThickness);
const vec4 nubisClear = vec4(0.0, 0.0, 0.0, 1.0);
const int nubisViewSteps = 80;

vec3 nubisCamera() {
    return vec3(0.0, cameraPosition.y, 0.0);
}

float cloudBaseAltitude() {
    return nubisBaseHeight;
}

float nubisAltitude(vec3 p) {
    float axis = nubisRadiusAtWorldZero + p.y;
    float radius = length(vec3(p.x, axis, p.z));
    return p.y + dot(p.xz, p.xz) / (radius + axis);
}

bool nubisSphereRoots(vec3 p, vec3 direction, float height, out vec2 roots) {
    float b = dot(p.xz, direction.xz) + (nubisRadiusAtWorldZero + p.y) * direction.y;
    float c = (p.y - height) * (2.0 * nubisRadiusAtWorldZero + p.y + height) + dot(p.xz, p.xz);
    float disc = b * b - c;
    if (disc < 0.0) return false;
    float root = sqrt(disc);
    float q = -b - (b >= 0.0 ? root : -root);
    if (abs(q) < 1e-5) {
        roots = vec2(-b);
    } else {
        float other = c / q;
        roots = vec2(min(q, other), max(q, other));
    }
    return true;
}

// A shell can have a second lobe after the ray crosses its inner sphere.
void nubisShellSpans(vec3 origin, vec3 direction, vec2 altitudes, float maxDistance,
                     out vec2 nearSpan, out vec2 farSpan) {
    nearSpan = vec2(0.0);
    farSpan = vec2(0.0);

    vec2 outer;
    if (!nubisSphereRoots(origin, direction, altitudes.y, outer)) return;
    vec2 span = vec2(max(outer.x, 0.0), min(outer.y, maxDistance));
    if (span.y <= span.x) return;

    vec2 inner;
    if (!nubisSphereRoots(origin, direction, altitudes.x, inner)
            || inner.y <= span.x || inner.x >= span.y) {
        nearSpan = span;
        return;
    }
    if (span.x < inner.x) nearSpan = vec2(span.x, inner.x);
    if (inner.y < span.y) farSpan = vec2(inner.y, span.y);
}

float nubisGroundLimit(vec3 origin, vec3 direction, float maxDistance) {
    vec2 ground;
    if (nubisSphereRoots(origin, direction, nubisPlanetGroundY, ground) && ground.x > 0.0) {
        return min(maxDistance, ground.x);
    }
    return maxDistance;
}

vec3 nubisRadialUp(vec3 p) {
    return normalize(vec3(p.x, nubisRadiusAtWorldZero + p.y, p.z));
}

vec3 nubisAerialTransmittance(vec3 start, vec3 direction, float distance) {
    #ifdef AERIAL_PERSPECTIVE
    vec3 end = start + direction * distance;
    float r0 = atmoRadiusAtWorldHeight(nubisAltitude(start));
    float r1 = atmoRadiusAtWorldHeight(nubisAltitude(end));
    float mu0 = dot(direction, nubisRadialUp(start));
    float mu1 = dot(direction, nubisRadialUp(end));

    // The ratio of collinear paths to the top of the atmosphere gives the segment.
    // Reverse the paths when the forward extension would pass through the planet.
    if (atmoHitsGround(r0, mu0)) {
        vec3 fromEnd = sampleAtmoTransmittance(r1, -mu1);
        vec3 fromStart = sampleAtmoTransmittance(r0, -mu0);
        return saturate(fromEnd / max(fromStart, vec3(1e-5)));
    }
    vec3 fromStart = sampleAtmoTransmittance(r0, mu0);
    vec3 fromEnd = sampleAtmoTransmittance(r1, mu1);
    return saturate(fromStart / max(fromEnd, vec3(1e-5)));
    #else
    return vec3(1.0);
    #endif
}

vec3 nubisDirect(vec3 p, vec3 direction) {
    float radius = atmoRadiusAtWorldHeight(nubisAltitude(p));
    vec3 normal = nubisRadialUp(p);
    float mu = dot(normal, direction);
    vec3 power = isNight() ? ATMO_MOON_IRRADIANCE : ATMO_SUN_IRRADIANCE;
    return power * sampleAtmoTransmittance(radius, max(mu, 0.0))
         * smoothstep(-0.01, 0.05, mu) * (1.0 - 0.84 * rainStrength);
}

void nubisViewSpans(vec3 origin, vec3 ray, float limit, out vec2 first, out vec2 second) {
    limit = nubisGroundLimit(origin, ray, min(limit, nubisTraceDistance));
    nubisShellSpans(origin, ray, nubisAltitudes, limit, first, second);
}

uint nubisHash(ivec3 cell, uint seed) {
    uint h = uint(cell.x) * 1597334677u ^ uint(cell.y) * 3812015801u ^ uint(cell.z) * 2798796415u ^ seed;
    h = (h ^ (h >> 16u)) * 2246822519u;
    h = (h ^ (h >> 13u)) * 3266489917u;
    return h ^ (h >> 16u);
}

float nubisLattice(ivec3 cell, uint seed) {
    return float(nubisHash(cell, seed)) * (1.0 / 4294967295.0);
}

float nubisNoise2(vec2 p, float scale, uint seed) {
    vec2 latticePosition = p / scale;
    ivec2 cell = ivec2(floor(latticePosition));
    vec2 f = fract(latticePosition);
    vec2 u = f * f * (3.0 - 2.0 * f);
    float a = mix(nubisLattice(ivec3(cell.x, 0, cell.y), seed),
                  nubisLattice(ivec3(cell.x + 1, 0, cell.y), seed), u.x);
    float b = mix(nubisLattice(ivec3(cell.x, 0, cell.y + 1), seed),
                  nubisLattice(ivec3(cell.x + 1, 0, cell.y + 1), seed), u.x);
    return mix(a, b, u.y);
}

float nubisNoise3(vec3 p, float scale, uint seed) {
    vec3 latticePosition = p / scale;
    ivec3 cell = ivec3(floor(latticePosition));
    vec3 f = fract(latticePosition);
    vec3 u = f * f * (3.0 - 2.0 * f);
    float a = mix(nubisLattice(cell, seed), nubisLattice(cell + ivec3(1, 0, 0), seed), u.x);
    float b = mix(nubisLattice(cell + ivec3(0, 1, 0), seed), nubisLattice(cell + ivec3(1, 1, 0), seed), u.x);
    float c = mix(nubisLattice(cell + ivec3(0, 0, 1), seed), nubisLattice(cell + ivec3(1, 0, 1), seed), u.x);
    float d = mix(nubisLattice(cell + ivec3(0, 1, 1), seed), nubisLattice(cell + ivec3(1, 1, 1), seed), u.x);
    return mix(mix(a, b, u.y), mix(c, d, u.y), u.z);
}

float nubisGradient2(ivec2 cell, vec2 delta, uint seed) {
    uint direction = nubisHash(ivec3(cell.x, 0, cell.y), seed) & 7u;
    float signX = (direction & 1u) != 0u ? -1.0 : 1.0;
    if ((direction & 4u) == 0u) {
        return signX * ((direction & 2u) != 0u ? delta.y : delta.x);
    }
    float signZ = (direction & 2u) != 0u ? -1.0 : 1.0;
    return dot(vec2(signX, signZ), delta) * 0.7071067812;
}

float nubisPerlin2(vec2 p, uint seed) {
    ivec2 cell = ivec2(floor(p));
    vec2 f = fract(p);
    vec2 t = f * f * f * (f * (6.0 * f - 15.0) + 10.0);
    float a = mix(nubisGradient2(cell, f, seed),
                  nubisGradient2(cell + ivec2(1, 0), f - vec2(1, 0), seed), t.x);
    float b = mix(nubisGradient2(cell + ivec2(0, 1), f - vec2(0, 1), seed),
                  nubisGradient2(cell + ivec2(1, 1), f - vec2(1, 1), seed), t.x);
    return saturate(0.5 + 0.72 * mix(a, b, t.y));
}

float nubisWorleyDistance2(vec2 p, uint seed) {
    ivec2 cell = ivec2(floor(p));
    vec2 f = fract(p);
    float nearest = 1.0;
    for (int z = -1; z <= 1; ++z) {
        for (int x = -1; x <= 1; ++x) {
            ivec2 step = ivec2(x, z);
            ivec2 point = cell + step;
            ivec3 featureCell = ivec3(point.x, 0, point.y);
            vec2 feature = 0.08 + 0.84 * vec2(nubisLattice(featureCell, seed),
                                             nubisLattice(featureCell, seed + 31u));
            vec2 delta = vec2(step) + feature - f;
            nearest = min(nearest, dot(delta, delta));
        }
    }
    return sqrt(nearest);
}

float nubisCloudFootprint(vec2 p, uint seed) {
    vec2 warp = vec2(nubisPerlin2(0.54 * p, seed + 301u),
                     nubisPerlin2(0.54 * vec2(-p.y, p.x), seed + 311u)) - 0.5;
    vec2 q = p + 0.20 * warp;
    float perlin = 0.73 * nubisPerlin2(q, seed + 337u)
                 + 0.27 * nubisPerlin2(1.83 * vec2(q.y, -q.x), seed + 353u);
    float connected = smoothstep(0.25, 0.78, perlin);
    if (nubisCloudBreakup == 0.0) return connected;

    float distance = nubisWorleyDistance2(vec2(0.91, 1.06) * q, seed + 431u);
    float threshold = 0.55 * smoothstep(0.14, 0.78, distance);
    float remapped = saturate((perlin - threshold) / (1.0 - threshold));
    return mix(connected, smoothstep(0.08, 0.70, remapped), nubisCloudBreakup);
}

vec3 nubisWeather(vec2 xz) {
    const float weatherRatio = nubisWeatherScale / 21000.0;
    vec2 warp = vec2(nubisNoise2(xz, 18000.0 * weatherRatio, nubisSeed + 17u),
                     nubisNoise2(vec2(xz.y, -xz.x), 18000.0 * weatherRatio, nubisSeed + 89u)) - 0.5;
    vec2 p = xz + (4400.0 * weatherRatio) * warp;
    float regional = nubisNoise2(p, nubisWeatherScale, nubisSeed + 151u);
    vec2 rotated = vec2(0.84 * p.x - 0.54 * p.y, 0.54 * p.x + 0.84 * p.y);
    float footprint = nubisCloudFootprint(rotated / nubisFootprintScale, nubisSeed);
    float coverage = smoothstep(0.30, 0.73, 0.53 * regional + 0.47 * footprint + nubisCoverageBias);
    float type = saturate(nubisNoise2(p, 10000.0 * weatherRatio, nubisSeed + 383u) + nubisTypeBias);
    float thickness = nubisMaxThickness * mix(0.21, 1.0, 0.65 * coverage + 0.35 * type);
    return vec3(coverage, type, thickness);
}

float nubisVertical(float height, float type) {
    const int segments = 1024;
    float column = height * float(segments), row = type * 3.0;
    int left = min(int(column), segments - 1), lower = min(int(row), 2);
    vec2 f = vec2(column - float(left), row - float(lower));
    float a = mix(texelFetch(nubisVerticalLut, ivec2(left, lower), 0).r,
                  texelFetch(nubisVerticalLut, ivec2(left + 1, lower), 0).r, f.x);
    float b = mix(texelFetch(nubisVerticalLut, ivec2(left, lower + 1), 0).r,
                  texelFetch(nubisVerticalLut, ivec2(left + 1, lower + 1), 0).r, f.x);
    return mix(a, b, f.y);
}

float nubisDensity(vec3 position, bool erode) {
    float seconds = cloudWorldSeconds();
    vec2 worldXZ = vec2(cameraPositionInt.xz) + cameraPositionFract.xz;
    vec2 xz = position.xz + (worldXZ - seconds * nubisWindVelocity);
    float y = nubisAltitude(position);
    vec3 weather = nubisWeather(xz);
    float height = (y - nubisBaseHeight) / weather.z;
    if (weather.x <= 0.0 || height <= 0.0 || height >= 1.0) return 0.0;
    float vertical = nubisVertical(height, weather.y);
    if (vertical <= 0.0) return 0.0;

    // Move the body and erosion through the weather field at slightly different velocities.
    vec2 bodyXZ = xz + vec2(0.29, -0.13) * y - seconds * vec2(0.8, -0.4);
    float sx = bodyXZ.x, sz = bodyXZ.y;
    float body = 0.57 * nubisNoise3(vec3(sx, y, sz), nubisBodyScale, nubisSeed + 433u)
               + 0.29 * nubisNoise3(vec3(sz, 1.3 * y, -sx), nubisBodyScale * (530.0 / 1050.0), nubisSeed + 574u)
               + 0.14 * nubisNoise3(vec3(0.70 * sx - 0.71 * sz, y, 0.71 * sx + 0.70 * sz),
                                   nubisBodyScale * (265.0 / 1050.0), nubisSeed + 679u);
    float shape = saturate((body - (1.0 - weather.x)) / max(weather.x, 1e-5)) * vertical;
    if (!erode || shape <= 0.0) return shape;

    vec2 detailXZ = bodyXZ - seconds * vec2(-0.35, 1.35);
    float detail = 0.66 * nubisNoise3(vec3(detailXZ.x, y, detailXZ.y), nubisDetailScale, nubisSeed + 791u)
                 + 0.34 * nubisNoise3(vec3(-detailXZ.y, y, detailXZ.x), nubisDetailScale * (70.0 / 155.0), nubisSeed + 857u);
    float erosion = nubisErosionStrength * detail * (1.0 - shape);
    return saturate((shape - erosion) / (1.0 - erosion));
}

float nubisDistanceFade(float distance) {
    return 1.0 - smoothstep(55000.0, nubisTraceDistance, distance);
}

float nubisLightDepth(vec3 position, vec3 lightDir) {
    vec2 roots;
    if (!nubisSphereRoots(position, lightDir, nubisAltitudes.y, roots)) return 0.0;
    float end = min(roots.y, nubisTraceDistance);

    // Resolve nearby occluders while integrating the whole remaining cloud column.
    vec4 boundaries = vec4(min(vec3(135.0, 445.0, 1095.0), end * vec3(0.10, 0.30, 0.60)), end);
    vec4 starts = vec4(0.0, boundaries.xyz);
    vec4 widths = boundaries - starts;
    vec4 midpoints = (starts + boundaries) * 0.5;
    float depth = 0.0;
    for (int i = 0; i < 4; ++i) {
        depth += nubisDensity(position + lightDir * midpoints[i], false) * widths[i];
    }
    return depth * nubisExtinction;
}

float nubisPhase(float cosine, float g) {
    float k = max(1.0 + g * g - 2.0 * g * cosine, 0.01);
    return (1.0 - g * g) * (0.25 * INV_PI) / (k * sqrt(k));
}

float nubisJitter(ivec2 pixel) {
    #ifdef TAA_ENABLED
    return stbn2D(pixel, frameCounter, 3u).x;
    #else
    return stbn2D(pixel, 0, 3u).x;
    #endif
}

vec4 nubisMarch(vec3 origin, vec3 ray, vec2 span, int stepCap, float jitter) {
    float lengthInCloud = span.y - span.x;
    if (lengthInCloud <= 0.0) return nubisClear;
    int steps = clamp(int(ceil(lengthInCloud / (54.0 + 0.003 * span.x))), 1, stepCap);
    // Sample more densely near the camera while covering the entire span.
    const float growthDistance = 22222.2222;
    float ratio = pow((growthDistance + span.y) / (growthDistance + span.x), 1.0 / float(steps));
    float width = (growthDistance + span.x) * (ratio - 1.0);
    float distance = span.x;
    float transmittance = 1.0;
    float meanDistance = 0.0;
    float litOpacity = 0.0;
    vec2 scatter = vec2(0.0);
    vec3 lightDir = getShadowLightDir();
    float phase = mix(nubisPhase(dot(ray, lightDir), -0.22), nubisPhase(dot(ray, lightDir), 0.62), 0.74);
    for (int i = 0; i < steps; ++i) {
        float stepWidth = i == steps - 1 ? max(span.y - distance, 0.0) : width;
        float t = distance + mix(0.20, 0.80, jitter) * stepWidth;
        distance += stepWidth;
        width *= ratio;
        vec3 position = origin + ray * t;
        float density = nubisDensity(position, true);
        if (density <= 0.0001) continue;

        float segmentT = exp(-density * nubisExtinction * nubisDistanceFade(t) * stepWidth);
        // The background can contain a bright solar disc. Keep integrating extinction
        // after local in-scattering becomes negligible.
        if (transmittance > nubisScatterMinT) {
            float weight = transmittance * (1.0 - segmentT);
            float lightDepth = nubisLightDepth(position, lightDir);
            float sunScatter = phase * exp(-lightDepth) + 0.09 * exp(-0.24 * lightDepth);
            float skyScatter = mix(0.38, 1.05, exp(-0.32 * lightDepth));
            scatter += vec2(sunScatter, skyScatter) * weight;
            meanDistance += t * weight;
            litOpacity += weight;
        }
        transmittance *= segmentT;
        if (transmittance < nubisTraceMinT) break;
    }
    float opacity = 1.0 - transmittance;
    if (opacity <= 1e-5) return nubisClear;

    meanDistance /= litOpacity;
    vec3 center = origin + ray * meanDistance;
    vec3 solar = nubisDirect(center, lightDir);
    vec3 ambient = evalSkyAtmosphere(vec3(0.0, 1.0, 0.0), false);
    vec3 radiance = solar * scatter.x + ambient * scatter.y;
    vec3 aerialT = nubisAerialTransmittance(origin, ray, meanDistance);
    radiance = mix(evalSkyAtmosphere(ray, false) * opacity, radiance, aerialT);
    return vec4(radiance, transmittance);
}

vec4 nubisTraceSpans(vec3 origin, vec3 ray, vec2 first, vec2 second, int steps, float jitter) {
    vec4 cloud = nubisMarch(origin, ray, first, steps, jitter);
    if (cloud.a <= nubisTraceMinT || second.y <= second.x) return cloud;
    vec4 back = nubisMarch(origin, ray, second, steps, jitter);
    return vec4(cloud.rgb + cloud.a * back.rgb, cloud.a * back.a);
}

vec4 traceClouds(vec3 ray, float maxDistance, int maxSteps) {
    vec3 origin = nubisCamera();
    vec2 first, second;
    nubisViewSpans(origin, ray, maxDistance, first, second);
    return nubisTraceSpans(origin, ray, first, second, maxSteps, 0.5);
}

float nubisShadowDepth(vec3 origin, vec3 sun, vec2 span) {
    if (span.y <= span.x) return 0.0;
    const int steps = 16;
    float width = (span.y - span.x) / float(steps);
    float depth = 0.0;
    for (int i = 0; i < steps; ++i) {
        float t = span.x + (float(i) + 0.5) * width;
        depth += nubisDensity(origin + sun * t, true) * nubisDistanceFade(t);
    }
    return nubisExtinction * width * depth;
}

float nubisShadowTransmittance(vec3 origin, vec3 sun) {
    if (sun.y <= 0.045) return 1.0;
    vec2 first, second;
    nubisViewSpans(origin, sun, nubisTraceDistance, first, second);
    return exp(-nubisShadowDepth(origin, sun, first) - nubisShadowDepth(origin, sun, second));
}

#ifndef STAGE_CLOUD_LIGHT_WRITE
float evalCloudShadow(vec3 worldPos, vec3 lightDir) {
    #ifdef CLOUD_SHADOWS
    if (lightDir.y <= 0.045) return 1.0;
    vec3 p = worldPos + nubisCamera();
    if (nubisAltitude(p) >= nubisBaseHeight) return nubisShadowTransmittance(p, lightDir);
    vec2 groundXZ = p.xz - lightDir.xz * (p.y / lightDir.y);
    vec2 uv = groundXZ / nubisShadowExtent + 0.5;
    vec2 edgeDistance = abs(uv - 0.5);
    float edge = 1.0 - smoothstep(0.43, 0.50, max(edgeDistance.x, edgeDistance.y));
    if (edge <= 0.0) return 1.0;
    return mix(1.0, textureLod(colortex12, uv, 0.0).r, edge);
    #else
    return 1.0;
    #endif
}
#endif

#endif
