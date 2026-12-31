
// One-time precomputation of a 257x257 periodic volumetric blocky-cloud atlas in colortex11:
//   .r = binary (0/1) clear-sky well-separated cloud island mask (controlled by CLOUD_COVERAGE)
//   .g = binary (0/1) overcast/rain cloud mask
//   .b = 5x5 Gaussian-filtered clear mask for smooth Beer-Lambert optical depth & ground shadow penumbras
//   .a = 5x5 Gaussian-filtered rain mask
// Combines domain-warped periodic Worley island separation with isotropic multi-octave FBM so
// clouds form distinct, naturally varied cumulus islands with generous open sky channels.
#define STAGE_CLOUD_NOISE_WRITE
#include "/program/IrisBindings.glsl"

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
const ivec3 workGroups = ivec3(33, 33, 1);

#if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 0

vec2 cloudHash22(ivec2 cell, uint seed) {
    uvec2 u = uvec2(cell + 8192);
    uint h1 = u.x * 374761393u + u.y * 668265263u + seed * 1442695041u;
    h1 = (h1 ^ (h1 >> 13u)) * 1274126177u;
    h1 ^= (h1 >> 16u);

    uint h2 = u.x * 668265263u + u.y * 374761393u + (seed + 31u) * 2246822519u;
    h2 = (h2 ^ (h2 >> 13u)) * 1274126177u;
    h2 ^= (h2 >> 16u);

    return vec2(float(h1 & 0x00ffffffu), float(h2 & 0x00ffffffu)) * (1.0 / 16777216.0);
}

vec2 cloudNoiseCell(vec2 uv, int pxPeriod, int pyPeriod, out ivec2 cell) {
    vec2 p = uv * vec2(pxPeriod, pyPeriod);
    cell = ivec2(floor(p));
    return p - vec2(cell);
}

int wrapCloudCell(int index, int period) {
    return (index % period + period) % period;
}

float tileValueNoise2D(vec2 uv, int pxPeriod, int pyPeriod, uint seed) {
    ivec2 i0;
    vec2 f = cloudNoiseCell(uv, pxPeriod, pyPeriod, i0);
    // C2-continuous quintic interpolation
    vec2 u = quinticFade(f);

    ivec2 c00 = ivec2(wrapCloudCell(i0.x, pxPeriod), wrapCloudCell(i0.y, pyPeriod));
    ivec2 c10 = ivec2(wrapCloudCell(i0.x + 1, pxPeriod), c00.y);
    ivec2 c01 = ivec2(c00.x, wrapCloudCell(i0.y + 1, pyPeriod));
    ivec2 c11 = ivec2(c10.x, c01.y);

    float v00 = cloudHash22(c00, seed).x;
    float v10 = cloudHash22(c10, seed).x;
    float v01 = cloudHash22(c01, seed).x;
    float v11 = cloudHash22(c11, seed).x;
    return mix(mix(v00, v10, u.x), mix(v01, v11, u.x), u.y);
}

// Periodic Worley F1 island kernel (1 - distance) breaks up connected noise ridges into distinct clouds.
float tileWorley2D(vec2 uv, int pxPeriod, int pyPeriod, uint seed) {
    ivec2 i0;
    vec2 f = cloudNoiseCell(uv, pxPeriod, pyPeriod, i0);

    float minD2 = 10.0;
    for (int dy = -1; dy <= 1; ++dy) {
        for (int dx = -1; dx <= 1; ++dx) {
            ivec2 cc = ivec2(
                wrapCloudCell(i0.x + dx, pxPeriod),
                wrapCloudCell(i0.y + dy, pyPeriod)
            );
            vec2 r = cloudHash22(cc, seed);
            vec2 o = vec2(float(dx), float(dy)) + (0.12 + 0.76 * r) - f;
            minD2 = min(minD2, dot(o, o));
        }
    }
    return clamp(1.0 - sqrt(minD2), 0.0, 1.0);
}

// Balanced domain-warped Worley + multi-scale FBM: well-separated organic cumulus islands.
float evalCloudIslandField(vec2 uv) {
    vec2 warp = vec2(
        tileValueNoise2D(uv, 10, 10, 101u) - 0.5,
        tileValueNoise2D(uv, 10, 10, 137u) - 0.5
    ) * 0.028;
    vec2 wuv = fract(uv + warp);

    float w0  = tileWorley2D(wuv,     11, 14, 11u);
    float n0  = tileValueNoise2D(wuv, 13, 17, 47u);
    float n1  = tileValueNoise2D(wuv, 26, 34, 71u);
    float n2  = tileValueNoise2D(wuv, 52, 64, 83u);
    float env = tileValueNoise2D(uv,   5,  6, 97u);
    return w0 * 0.28 + n0 * 0.34 + n1 * 0.22 + n2 * 0.08 + env * 0.08;
}

#endif

void main() {
    #if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 0
    ivec2 px = ivec2(gl_GlobalInvocationID.xy);
    if (px.x >= 257 || px.y >= 257) return;

    ivec2 cell = px & 255;
    // Default CLOUD_COVERAGE = 0.45 -> threshold ~0.618 (~20% airy well-spaced sky coverage).
    float clearThresh = mix(0.690, 0.530, clamp(float(CLOUD_COVERAGE), 0.0, 1.0));
    float rainThresh  = 0.515; // ~56% moody overcast rain deck

    float centerField = evalCloudIslandField(vec2(cell) * (1.0 / 256.0));
    float clearMask   = (centerField > clearThresh) ? 1.0 : 0.0;
    float rainMask    = (centerField > rainThresh)  ? 1.0 : 0.0;

    // 5x5 binomial Gaussian pre-filter of both masks for smooth optical-depth & shadow penumbras.
    const float gw[5] = float[5](1.0, 4.0, 6.0, 4.0, 1.0);
    float clearSoft = 0.0;
    float rainSoft  = 0.0;
    float wSum = 0.0;
    for (int dy = -2; dy <= 2; ++dy) {
        for (int dx = -2; dx <= 2; ++dx) {
            float w = gw[dx + 2] * gw[dy + 2];
            ivec2 sc = (cell + ivec2(dx, dy)) & 255;
            float f = evalCloudIslandField(vec2(sc) * (1.0 / 256.0));
            clearSoft += ((f > clearThresh) ? 1.0 : 0.0) * w;
            rainSoft  += ((f > rainThresh)  ? 1.0 : 0.0) * w;
            wSum += w;
        }
    }
    clearSoft /= wSum;
    rainSoft  /= wSum;

    imageStore(colorimg11, px, vec4(clearMask, rainMask, clearSoft, rainSoft));
    #endif
}
