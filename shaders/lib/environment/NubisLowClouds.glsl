#ifndef LIB_NUBIS_LOW_CLOUDS_GLSL
#define LIB_NUBIS_LOW_CLOUDS_GLSL

#include "/lib/sampling/BlueNoise.glsl"
#include "/lib/environment/NubisDomain.glsl"
#include "/lib/environment/CloudLighting.glsl"

uniform sampler2D nubisVerticalLut;

const float nubisShadowExtent = 4096.0;
// Beer–Lambert extinction per meter at unit cloud density.
const float nubisExtinction = 0.012;
const float nubisScatterMinT = 0.009;
const float nubisTraceMinT = 1e-5;
const vec2 nubisAltitudes = vec2(nubisBaseHeight, nubisBaseHeight + nubisMaxThickness);
const vec4 nubisClear = vec4(0.0, 0.0, 0.0, 1.0);
const int nubisViewSteps = 112;

vec3 nubisCamera() {
    return vec3(0.0, cameraPosition.y, 0.0);
}

float cloudBaseAltitude() {
    return nubisBaseHeight;
}

bool nubisSphereRoots(vec3 p, vec3 direction, float height, out vec2 roots) {
    float b = dot(p.xz, direction.xz) + (atmoRadiusAtWorldZero + p.y) * direction.y;
    float c = (p.y - height) * (2.0 * atmoRadiusAtWorldZero + p.y + height) + dot(p.xz, p.xz);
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
    if (nubisSphereRoots(origin, direction, atmoPlanetGroundY, ground) && ground.x > 0.0) {
        return min(maxDistance, ground.x);
    }
    return maxDistance;
}

vec3 nubisAerialTransmittance(vec3 start, vec3 direction, float distance) {
    vec3 end = start + direction * distance;
    float r0 = atmoRadiusAtWorldHeight(cloudAltitudeAt(start));
    float r1 = atmoRadiusAtWorldHeight(cloudAltitudeAt(end));
    float mu0 = dot(direction, cloudUpAt(start));
    float mu1 = dot(direction, cloudUpAt(end));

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
}

void nubisViewSpans(vec3 origin, vec3 ray, float limit, out vec2 first, out vec2 second) {
    limit = nubisGroundLimit(origin, ray, min(limit, nubisTraceDistance));
    nubisShellSpans(origin, ray, nubisAltitudes, limit, first, second);
}

// Four neighbouring lattice values in (00, 10, 01, 11) order.
// Evaluate the same integer mix for a row pair, sharing axis products.
uvec4 nubisHash4(uvec4 h) {
    h = (h ^ (h >> 16u)) * 2246822519u;
    h = (h ^ (h >> 13u)) * 3266489917u;
    return h ^ (h >> 16u);
}

uvec4 nubisXZKeys(ivec2 cell, uint seed) {
    uvec2 x = uvec2(cell.x, cell.x + 1) * 1597334677u;
    uvec2 z = uvec2(cell.y, cell.y + 1) * 2798796415u;
    return x.xyxy ^ z.xxyy ^ seed;
}

vec4 nubisLattice4(uvec4 keys) {
    return vec4(nubisHash4(keys)) * (1.0 / 4294967295.0);
}

float nubisBilinear(vec4 v, vec2 u) {
    vec2 rows = mix(v.xz, v.yw, u.x);
    return mix(rows.x, rows.y, u.y);
}

float nubisNoise2(int layer, vec2 position, uint seed) {
    vec2 p = nubisLocalGrid(layer, position);
    ivec2 cell = nubisOrigin[layer].cell + ivec2(floor(p));
    return nubisBilinear(nubisLattice4(nubisXZKeys(cell, seed)), smoothstep(0.0, 1.0, fract(p)));
}

float nubisNoise3(int layer, vec2 position, float latticeY, uint seed) {
    vec2 xz = nubisLocalGrid(layer, position);
    ivec2 cell = nubisOrigin[layer].cell + ivec2(floor(xz));
    int y = int(floor(latticeY));
    vec3 u = smoothstep(0.0, 1.0, fract(vec3(xz.x, latticeY, xz.y)));
    uvec4 keys = nubisXZKeys(cell, seed);
    vec4 low = nubisLattice4(keys ^ (uint(y) * 3812015801u));
    vec4 high = nubisLattice4(keys ^ (uint(y + 1) * 3812015801u));
    // Keep the original x, y, z interpolation order.
    vec2 a = mix(low.xz, low.yw, u.x);
    vec2 b = mix(high.xz, high.yw, u.x);
    vec2 z = mix(a, b, u.y);
    return mix(z.x, z.y, u.z);
}

vec4 nubisGradients(ivec2 cell, vec2 f, uint seed) {
    uvec4 d = nubisHash4(nubisXZKeys(cell, seed));
    vec4 dx = f.x - vec4(0, 1, 0, 1);
    vec4 dz = f.y - vec4(0, 0, 1, 1);
    bvec4 useZ = notEqual(d & 2u, uvec4(0u));
    vec4 signX = mix(vec4(1.0), vec4(-1.0), notEqual(d & 1u, uvec4(0u)));
    vec4 signZ = mix(vec4(1.0), vec4(-1.0), useZ);
    vec4 axial = signX * mix(dx, dz, useZ);
    vec4 diagonal = (signX * dx + signZ * dz) * 0.7071067812;
    return mix(axial, diagonal, notEqual(d & 4u, uvec4(0u)));
}

vec2 nubisNoiseCell(int layer, vec2 position, vec2 warp, out ivec2 cell) {
    vec2 p = nubisLocalGrid(layer, position) + warp;
    cell = nubisOrigin[layer].cell + ivec2(floor(p));
    return fract(p);
}

float nubisPerlin2(int layer, vec2 position, vec2 warp, uint seed) {
    ivec2 cell;
    vec2 f = nubisNoiseCell(layer, position, warp, cell);
    return saturate(0.5 + 0.72 * nubisBilinear(nubisGradients(cell, f, seed), quinticFade(f)));
}

float nubisWorleyDistance2(int layer, vec2 position, vec2 warp, uint seed) {
    ivec2 cell;
    vec2 f = nubisNoiseCell(layer, position, warp, cell);
    float nearest = 1.0;
    for (int z = -1; z <= 1; ++z) {
        for (int x = -1; x <= 1; ++x) {
            ivec2 step = ivec2(x, z);
            ivec2 point = cell + step;
            uint key = uint(point.x) * 1597334677u ^ uint(point.y) * 2798796415u;
            vec2 feature = 0.08 + 0.84 * nubisLattice4(uvec4(seed, seed + 31u, 0u, 0u) ^ key).xy;
            vec2 delta = vec2(step) + feature - f;
            nearest = min(nearest, dot(delta, delta));
        }
    }
    return sqrt(nearest);
}

float nubisCloudFootprint(vec2 p, uint seed) {
    vec2 warp = 0.20 * (vec2(nubisPerlin2(nubisFootprintWarpXGrid, p, vec2(0.0), seed + 301u),
                             nubisPerlin2(nubisFootprintWarpZGrid, p, vec2(0.0), seed + 311u)) - 0.5);
    float perlin = 0.73 * nubisPerlin2(nubisFootprintMainGrid, p, warp, seed + 337u)
                 + 0.27 * nubisPerlin2(nubisFootprintFineGrid, p, -1.83 * nubisQuarterTurn * warp, seed + 353u);
    float connected = smoothstep(0.25, 0.78, perlin);
    if (nubisCloudBreakup == 0.0) return connected;

    float distance = nubisWorleyDistance2(nubisFootprintCellsGrid, p, vec2(0.91, 1.06) * warp, seed + 431u);
    float threshold = 0.55 * smoothstep(0.14, 0.78, distance);
    float remapped = saturate(inverseLerp(threshold, 1.0, perlin));
    return mix(connected, smoothstep(0.08, 0.70, remapped), nubisCloudBreakup);
}

vec2 nubisWeatherAt(vec2 xz) {
    vec2 warp = vec2(nubisNoise2(nubisWeatherWarpXGrid, xz, nubisSeed + 17u), nubisNoise2(nubisWeatherWarpZGrid, xz, nubisSeed + 89u)) - 0.5;
    vec2 p = xz + (4400.0 * nubisWeatherRatio) * warp;
    float regional = nubisNoise2(nubisRegionalCoverageGrid, p, nubisSeed + 151u);
    float footprint = nubisCloudFootprint(p, nubisSeed);
    float coverage = smoothstep(0.30, 0.73, 0.53 * regional + 0.47 * footprint + nubisCoverageBias);
    float type = saturate(nubisNoise2(nubisWeatherTypeGrid, p, nubisSeed + 383u) + nubisTypeBias);
    return vec2(coverage, type);
}

#ifndef STAGE_NUBIS_WEATHER_WRITE
vec2 nubisSampleWeather(vec2 xz) {
    vec2 grid = xz / nubisWeatherSpacing + nubisWeatherFraction;
    float edge = max(abs(grid.x + 0.5), abs(grid.y + 0.5));
    float outer = float(nubisWeatherSide / 2) - 0.5;
    vec2 cached = vec2(0.0);
    if (edge < outer) {
        ivec2 cell = (nubisWeatherCenter + ivec2(floor(grid))) & (nubisWeatherSide - 1);
        vec2 uv = (vec2(cell) + fract(grid) + 0.5) / float(nubisWeatherSide + 1);
        cached = textureLod(colortex11, uv, 0.0).rg;
        if (edge <= outer - 1.0) return cached;
    }
    // The border and the uncached exterior use the same procedural evaluation.
    vec2 weather = nubisWeatherAt(xz);
    return edge >= outer ? weather : mix(cached, weather, edge - (outer - 1.0));
}

vec3 nubisWeather(vec2 xz) {
    vec2 weather = nubisSampleWeather(xz);
    float coverage = weather.x, type = weather.y;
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

float nubisDensity(vec3 position) {
    vec2 xz = position.xz;
    float y = cloudAltitudeAt(position);
    vec3 weather = nubisWeather(xz);
    float height = (y - nubisBaseHeight) / weather.z;
    if (weather.x <= 0.0 || height <= 0.0 || height >= 1.0) return 0.0;
    float vertical = nubisVertical(height, weather.y);
    if (vertical <= 0.0) return 0.0;

    vec2 sheared = xz + vec2(0.29, -0.13) * y;
    float body = 0.57 * nubisNoise3(nubisBodyMainGrid, sheared, y / nubisBodyScale, nubisSeed + 433u)
               + 0.29 * nubisNoise3(nubisBodyMidGrid, sheared, 1.3 * y / (nubisBodyScale * (530.0 / 1050.0)), nubisSeed + 574u)
               + 0.14 * nubisNoise3(nubisBodyFineGrid, sheared, y / nubisBodyFineScale, nubisSeed + 679u);
    float shape = saturate((body - (1.0 - weather.x)) / max(weather.x, 1e-5)) * vertical;
    if (shape <= 0.0) return 0.0;

    float detail = 0.66 * nubisNoise3(nubisErosionMainGrid, sheared, y / nubisDetailScale, nubisSeed + 791u)
                 + 0.34 * nubisNoise3(nubisErosionFineGrid, sheared, y / (nubisDetailScale * (70.0 / 155.0)), nubisSeed + 857u);
    float erosion = nubisErosionStrength * detail * (1.0 - shape);
    return saturate(inverseLerp(erosion, 1.0, shape));
}

float nubisDistanceFade(float distance) {
    return 1.0 - smoothstep(55000.0, nubisTraceDistance, distance);
}

// A finite light subtends a wider footprint along a long grazing path.
// Start at the density field's native spacing, grow by the projected disc
// radius and clip the end bins. Moving the shell exit never moves earlier taps.
float nubisLightDepth(vec3 position, vec3 lightDir, float cosineRadius, int tap, int stride) {
    vec2 first, second;
    nubisShellSpans(position, lightDir, nubisAltitudes, nubisTraceDistance, first, second);
    float spacing = min(nubisDetailScale, 0.5 * nubisBodyFineScale);
    float growth = sqrt(1.0 - cosineRadius * cosineRadius) / cosineRadius;
    float base = spacing / growth;
    float rate = log2(1.0 + growth);
    float depth = 0.0;
    int spans = second.y > second.x ? 2 : 1;
    for (int part = 0; part < spans; ++part) {
        vec2 span = part == 0 ? first : second;
        vec2 bins = log2(1.0 + span / base) / rate;
        int stop = int(ceil(bins.y));
        for (int i = int(floor(bins.x)) + tap; i < stop; i += stride) {
            float scale = exp2(rate * float(i));
            float start = base * (scale - 1.0);
            float a = max(start, span.x);
            float b = min(start + spacing * scale, span.y);
            vec3 point = position + lightDir * (0.5 * (a + b));
            depth += nubisDensity(point) * max(0.0, b - a) * nubisExtinction;
            // The largest remaining scattering lobe is below 5e-5.
            if (depth > 32.0) return depth;
        }
    }
    return depth;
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

struct NubisMarchGrid {
    int steps;
    float ratio;
};
const float nubisGrowthDistance = 22222.2222;

NubisMarchGrid nubisMarchGrid(vec2 span, int cap) {
    int steps = clamp(int(ceil((span.y - span.x) / ((54.0 + 0.003 * span.x) * (80.0 / float(nubisViewSteps))))), 1, cap);
    float ratio = pow((nubisGrowthDistance + span.y) / (nubisGrowthDistance + span.x), 1.0 / float(steps));
    return NubisMarchGrid(steps, ratio);
}

vec2 nubisViewSample(vec3 origin, vec3 ray, vec2 span, NubisMarchGrid grid, int i, float jitter) {
    float along = (nubisGrowthDistance + span.x) * pow(grid.ratio, float(i));
    float start = along - nubisGrowthDistance;
    float width = i == grid.steps - 1 ? max(span.y - start, 0.0) : along * (grid.ratio - 1.0);
    float t = start + mix(0.20, 0.80, jitter) * width;
    float density = nubisDensity(origin + ray * t);
    float segmentT = density <= 0.0001 ? 1.0 : exp(-density * nubisExtinction * nubisDistanceFade(t) * width);
    return vec2(t, segmentT);
}

float nubisViewPhase(vec3 ray, vec3 lightDir) {
    float cosine = dot(ray, lightDir);
    return mix(nubisPhase(cosine, -0.22), nubisPhase(cosine, 0.62), 0.74);
}

vec3 nubisScatteringLobes(float depth) {
    return vec3(exp(-depth), 0.09 * exp(-0.24 * depth), mix(0.38, 1.05, exp(-0.32 * depth)));
}

// Keep the incident directions paired with their own phase and optical depth.
// At dawn and dusk both lights can reach the same cloud sample.
vec2 nubisShadowPair(vec3 p, CloudSky sky, int tap, int stride) {
    vec2 depth = vec2(0.0);
    if (sky.sun.fraction > 0.0)
        depth.x = nubisLightDepth(p, sky.sun.direction, sunCosRadius, tap, stride);
    if (sky.moon.fraction > 0.0)
        depth.y = nubisLightDepth(p, sky.moon.direction, moonCosRadius, tap, stride);
    return depth;
}

vec3 nubisTransport(vec3 ray, CloudSky sky, vec2 depth) {
    vec3 sun = nubisScatteringLobes(depth.x);
    vec3 moon = nubisScatteringLobes(depth.y);
    float sunlight = sky.sun.fraction > 0.0 ? nubisViewPhase(ray, sky.sun.direction) * sun.x + sun.y : 0.0;
    float moonlight = sky.moon.fraction > 0.0 ? nubisViewPhase(ray, sky.moon.direction) * moon.x + moon.y : 0.0;
    // Ambient occlusion interpolates the two directional estimates over
    // their shared visible arc. Direct visibility is evaluated independently.
    return vec3(sunlight, moonlight, mix(moon.z, sun.z, sky.sunWeight));
}

vec4 nubisRadiance(vec3 origin, vec3 ray, vec2 distances, float transmittance, vec3 scatter, vec3 airlight) {
    float mean = 0.5 * (distances.x + distances.y);
    vec3 sunDir = getSunDir();
    CloudLight light;
    // Resolve both opacity halves across the planet's shadow. Away from
    // the limb a single centroid suffices for the slowly changing flux.
    float limb = -atmoHorizonCos(atmoRadiusAtWorldHeight(nubisAltitudes.y))
               + nubisTraceDistance / atmoRadiusAtWorldZero + sqrt(1.0 - sunCosRadius * sunCosRadius);
    if (abs(sunDir.y) <= limb) {
        CloudLight front = cloudLightAt(origin + ray * distances.x, sunDir);
        CloudLight back  = cloudLightAt(origin + ray * distances.y, sunDir);
        light = CloudLight(0.5 * (front.sun + back.sun), 0.5 * (front.moon + back.moon));
    } else {
        light = cloudLightAt(origin + ray * mean, sunDir);
    }
    vec3 direct = light.sun * scatter.x + light.moon * scatter.y;
    vec3 aerialT = nubisAerialTransmittance(origin, ray, mean);
    return vec4(mix(airlight * (1.0 - transmittance),
                    direct + lumiFrame.cloudAmbient.rgb * scatter.z, aerialT), transmittance);
}

vec4 nubisMarch(vec3 origin, vec3 ray, vec2 span, int stepCap, float jitter) {
    if (span.y <= span.x) return nubisClear;
    NubisMarchGrid grid = nubisMarchGrid(span, stepCap);
    float transmittance = 1.0;
    float meanDistance = 0.0;
    float litOpacity = 0.0;
    vec3 scatter = vec3(0.0);
    vec3 sunDir = getSunDir();
    for (int i = 0; i < grid.steps; ++i) {
        vec2 sampleData = nubisViewSample(origin, ray, span, grid, i, jitter);
        float t = sampleData.x, segmentT = sampleData.y;
        if (segmentT >= 1.0) continue;
        // The background can contain a bright solar disc. Keep integrating extinction
        // after local in-scattering becomes negligible.
        if (transmittance > nubisScatterMinT) {
            float weight = transmittance * (1.0 - segmentT);
            vec3 p = origin + ray * t;
            CloudSky sky = cloudSkyAt(p, sunDir);
            vec2 depth = nubisShadowPair(p, sky, 0, 1);
            vec3 transfer = nubisTransport(ray, sky, depth);
            CloudLight incident = cloudIrradiance(sky, cloudUpAt(p));
            scatter += weight * (incident.sun * transfer.x + incident.moon * transfer.y
                               + lumiFrame.cloudAmbient.rgb * transfer.z);
            meanDistance += t * weight;
            litOpacity += weight;
        }
        transmittance *= segmentT;
        if (transmittance < nubisTraceMinT) break;
    }
    float opacity = 1.0 - transmittance;
    if (opacity <= 1e-5) return nubisClear;

    vec3 aerialT = nubisAerialTransmittance(origin, ray, meanDistance / litOpacity);
    return vec4(mix(diffuseAtmosphere(ray) * opacity, scatter, aerialT), transmittance);
}

vec4 nubisTraceSpans(vec3 origin, vec3 ray, vec2 first, vec2 second, int steps, float jitter) {
    vec4 cloud = nubisClear;
    int spans = second.y > second.x ? 2 : 1;
    for (int i = 0; i < spans; ++i) {
        vec4 layer = nubisMarch(origin, ray, i == 0 ? first : second, steps, jitter);
        cloud.rgb += cloud.a * layer.rgb;
        cloud.a *= layer.a;
        if (cloud.a <= nubisTraceMinT) break;
    }
    return cloud;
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
        depth += nubisDensity(origin + sun * t) * nubisDistanceFade(t);
    }
    return nubisExtinction * width * depth;
}

float nubisShadowTransmittance(vec3 origin, vec3 sun) {
    if (sun.y <= 0.045) return 1.0;
    vec2 first, second;
    nubisViewSpans(origin, sun, nubisTraceDistance, first, second);
    float depth = 0.0;
    int spans = second.y > second.x ? 2 : 1;
    for (int i = 0; i < spans; ++i)
        depth += nubisShadowDepth(origin, sun, i == 0 ? first : second);
    return exp(-depth);
}

#ifndef STAGE_CLOUD_LIGHT_WRITE
float evalCloudShadow(vec3 worldPos, vec3 lightDir) {
    #ifdef CLOUD_SHADOWS
    if (lightDir.y <= 0.045) return 1.0;
    vec3 p = worldPos + nubisCamera();
    if (cloudAltitudeAt(p) >= nubisBaseHeight) return nubisShadowTransmittance(p, lightDir);
    vec2 groundXZ = p.xz - lightDir.xz * (p.y / lightDir.y);
    vec2 uv = groundXZ / nubisShadowExtent + 0.5;
    vec2 edgeDistance = abs(uv - 0.5);
    float edge = 1.0 - smoothstep(0.43, 0.50, maxOf(edgeDistance));
    if (edge <= 0.0) return 1.0;
    return mix(1.0, textureLod(colortex12, uv, 0.0).r, edge);
    #else
    return 1.0;
    #endif
}
#endif

#endif // STAGE_NUBIS_WEATHER_WRITE

#endif
