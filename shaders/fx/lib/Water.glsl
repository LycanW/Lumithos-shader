#ifndef LIB_WATER_GLSL
#define LIB_WATER_GLSL

#include "/lib/Resources.glsl"

// ============================================================================
// Physical Water Optics: Anisotropic Swells, Wave Parallax, Chromatic Caustics,
// Crystal-Clear Turquoise Beer-Lambert Attenuation & Directional Subsurface Scattering
// ============================================================================

const float WATER_IOR = 1.333;

const int WATER_TILE_BLOCKS = 16384;
const int WATER_NOISE_CELLS = 128;

vec3 waterWorldPosition(vec3 cameraRelative) {
    // Anchor the tile to the sampled block, not to the block containing the eye.
    // Keep sub-block precision even at the world border. Height is not tiled.
    vec3 local = cameraRelative + cameraPositionFract;
    ivec3 block = cameraPositionInt + ivec3(floor(local));
    block.xz = ((block.xz + WATER_TILE_BLOCKS / 2) & (WATER_TILE_BLOCKS - 1)) - WATER_TILE_BLOCKS / 2;
    return vec3(block) + fract(local);
}

float waterHash12(vec2 p) {
    vec3 p3 = fract(vec3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

// Smooth quintic-interpolated value noise (C2 continuous -> zero facet creases in specular glints!).
float waterNoise(vec2 p) {
    ivec2 cell = ivec2(floor(p));
    vec2 lo = vec2(cell & (WATER_NOISE_CELLS - 1));
    vec2 hi = vec2((cell + 1) & (WATER_NOISE_CELLS - 1));
    vec2 f = fract(p);
    vec2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float a = waterHash12(lo);
    float b = waterHash12(vec2(hi.x, lo.y));
    float c = waterHash12(vec2(lo.x, hi.y));
    float d = waterHash12(hi);
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

float waterCurveTop(float x) {
    float inv = 1.0 - x;
    return 1.0 - inv * inv;
}

// Golden-angle rotation matrix for non-repeating multi-octave wave directions.
const mat2 WATER_ROT_GA = mat2(-0.73736888, 0.67549029, -0.67549029, -0.73736888);

// Snap the *composed* frequency of each octave. Translating a full world tile
// now advances both noise axes by whole lattice periods, even after rotation.
vec2 waterGrid(vec2 pos, mat2 basis, vec2 stretch) {
    const float units = float(WATER_TILE_BLOCKS / WATER_NOISE_CELLS);
    mat2 grid = mat2(round(basis[0] * stretch * units), round(basis[1] * stretch * units));
    return grid * (pos / units);
}

// A single world-space height field. Parallax traces its two main octaves;
// surface shading and refracted sunlight also sample the three fine octaves.
float evalWaterHeight(vec3 absPos, bool detail) {
    float t = frameTimeCounter;
    vec2 drift = vec2(0.38, 0.14) * t;
    vec2 p = absPos.xz - absPos.y * 0.1;

    vec2 windGrid = waterGrid(absPos.xz, mat2(0.08), vec2(1.0));
    float windEnv = waterNoise(windGrid + drift * 0.05);
    const mat2 primary = mat2(0.42);
    const mat2 secondary = WATER_ROT_GA * (primary * 1.95);

    float h = 0.0;
    h += waterNoise(waterGrid(p, primary, vec2(1.0, 0.60)) + drift + windEnv * 1.4) * 16.0;
    h += waterCurveTop(waterNoise(waterGrid(p, secondary, vec2(1.0, 0.35)) - drift * 1.15 - windEnv * 1.1)) * 12.0;

    if (detail) {
        float warp = h * 0.065;
        const mat2 detail1 = WATER_ROT_GA * (secondary * 1.75);
        const mat2 detail2 = WATER_ROT_GA * (detail1 * 1.45);
        const mat2 detail3 = WATER_ROT_GA * (detail2 * 1.40);
        vec2 shift = WATER_ROT_GA * (-0.25 * 1.75 * drift);
        const vec2 thin = vec2(1.0, 0.45), wide = vec2(1.0, 0.65);
        h += waterNoise(waterGrid(p, detail1, thin) + shift * thin + drift * 1.3 + warp) * 2.2;
        shift = WATER_ROT_GA * (shift * 1.45);
        h += waterNoise(waterGrid(p, detail2, thin) + shift * thin - drift * 1.5 + warp);
        shift = WATER_ROT_GA * (shift * 1.40);
        h += waterNoise(waterGrid(p, detail3, wide) + shift * wide + drift * 1.7 + warp) * 1.1;
    }

    float normH = 1.0 - h * (1.0 / 32.3);
    return normH * (saturate(windEnv * 1.8 - 0.5) * 0.65 + 0.35);
}

// Relief parallax march over the 2-swell water surface for real 3D stereo wave depth.
vec3 evalWaterParallax(vec3 absPos, vec3 viewDirWorld, float NdotU, float relief) {
    #ifdef WATER_PARALLAX
        if (NdotU > 0.995 && relief > 0.0) {
            const float waveRange = 0.38;
            const int STEPS = 10;
            const int REFINES = 4;

            // viewDirWorld points from eye -> surface (negative Y when looking down onto water).
            vec3 dir = viewDirWorld / (abs(viewDirWorld.y) + 0.14);
            dir.y = -1.0;
            vec3 stepDir = dir * (waveRange / float(STEPS));
            stepDir.xz *= 0.85 * float(WAVE_STRENGTH);

            vec3 basePos = absPos - stepDir * 4.0;
            vec3 stepVec = vec3(0.0);
            float h = 0.0;

            for (int i = min(frameCounter, 0); i < STEPS; ++i) {
                stepVec = stepDir * (float(i) + 0.5);
                h = evalWaterHeight(basePos + stepVec, false);
                if (h * waveRange > stepVec.y + waveRange) break;
            }
            for (int i = min(frameCounter, 0); i < REFINES; ++i) {
                stepDir *= 0.5;
                float sgn = (stepVec.y + waveRange > h * waveRange) ? 1.0 : -1.0;
                stepVec += stepDir * sgn;
                h = evalWaterHeight(basePos + stepVec, false);
            }
            return mix(absPos, basePos + stepVec, relief);
        }
    #endif
    return absPos;
}

vec3 evalWaterNormal(vec3 absPos, vec3 geoN, float slopeScale) {
    if (abs(geoN.y) < 0.5) return geoN;
    const float eps = 0.09;
    float hs[3];
    for (int i = min(frameCounter, 0); i < 3; ++i) {
        vec3 off = vec3(i == 1 ? eps : 0.0, 0.0, i == 2 ? eps : 0.0);
        hs[i] = evalWaterHeight(absPos + off, true);
    }
    vec2 slope = (vec2(hs[0]) - vec2(hs[1], hs[2])) * (2.6 * float(WAVE_STRENGTH) * slopeScale);
    return sign(geoN.y) * normalize(vec3(slope.x, 1.0, slope.y));
}

// Compress low wave-reflected elevations smoothly above the mesh horizon so Fresnel & raytrace agree.
vec3 stabilizeWaterNormal(vec3 N, vec3 geoN, vec3 V) {
    vec3 R = reflect(-V, N);
    float elev = dot(R, geoN);
    float shoulder = max(0.45 * dot(V, geoN), 0.0004);
    float minElev = min(0.002, 0.5 * shoulder);
    if (elev >= shoulder) return N;
    float span = shoulder - minElev;
    float corr = minElev + span * span / (span + shoulder - elev);
    R = normalize(R + (corr - elev) * geoN);
    return normalize(V + R);
}

// Exact water-to-air Fresnel including Total Internal Reflection outside Snell's window (~48.6 deg).
float evalSnellInternalFresnel(float NdotV) {
    float sinT2 = (WATER_IOR * WATER_IOR) * max(1.0 - NdotV * NdotV, 0.0);
    if (sinT2 >= 1.0) return 1.0;
    float cosT = sqrt(max(1.0 - sinT2, 0.0));
    float rs = (WATER_IOR * NdotV - cosT) / max(WATER_IOR * NdotV + cosT, 1e-5);
    float rp = (NdotV - WATER_IOR * cosT) / max(NdotV + WATER_IOR * cosT, 1e-5);
    return saturate(0.5 * (rs * rs + rp * rp));
}

// Height-correlated GGX for sun or moon glints on native and LOD surfaces.
vec3 translucentSunGlint(vec3 N, vec3 V, vec3 lightDir, vec3 F0, float roughness, bool water) {
    float NdotL = max(dot(N, lightDir), 0.0);
    vec3 H = normalize(lightDir + V);
    float NdotH = saturate(dot(N, H));
    float alpha = max(roughness * roughness, water ? 0.0008 : 0.002);
    float a2 = alpha * alpha;
    float denominator = NdotH * NdotH * (a2 - 1.0) + 1.0;
    float D = min(a2 / max(PI * denominator * denominator, 1e-6), water ? 4000.0 : 2000.0);
    float visibility = visSmithGGX(max(dot(N, V), 1e-4), NdotL, alpha);
    return fresnelSchlick(F0, saturate(dot(V, H))) * (D * visibility * NdotL);
}

// Horizontal travel to the receiver plane for light entering the very same
// wave field as the visible surface. No view-dependent normal stabilization.
vec2 refractedWaterOffset(vec3 entry, vec3 lightDir, float depthBelow) {
    vec3 normal = evalWaterNormal(entry, vec3(0.0, 1.0, 0.0), 1.0);
    vec3 ray = refract(-lightDir, normal, 1.0 / WATER_IOR);
    return ray.xz * (depthBelow / max(-ray.y, 0.01));
}

vec3 evalWaterCaustics(vec3 seabedAbsPos, vec3 lightDir, float waterPath) {
    #ifndef WATER_CAUSTICS
        return vec3(1.0);
    #endif
    float depthBelow = waterPath * max(lightDir.y, 0.0);
    if (lightDir.y <= 0.05 || depthBelow <= 0.02) return vec3(1.0);

    float depthMask = smoothstep(0.02, 0.45, depthBelow) * exp(-depthBelow * 0.065);
    if (depthMask <= 1e-3) return vec3(1.0);

    vec3 toSurface = -refract(-lightDir, vec3(0.0, 1.0, 0.0), 1.0 / WATER_IOR);
    vec3 entry = seabedAbsPos + toSurface * (depthBelow / toSurface.y);

    // Project a small surface patch down to the receiver. For a flat wave
    // field the offsets cancel and its area ratio is exactly one.
    const float span = 0.12;
    vec2 offs[3];
    for (int i = min(frameCounter, 0); i < 4; ++i) {
        vec3 p = entry;
        if (i == 2) p.x += span;
        else if (i == 3) p.z += span;
        vec2 o = refractedWaterOffset(p, lightDir, depthBelow);
        if (i == 0) entry.xz = seabedAbsPos.xz - o;
        else offs[i - 1] = o;
    }
    vec2 offset = offs[0];
    vec2 dx = vec2(1.0, 0.0) + (offs[1] - offset) / span;
    vec2 dz = vec2(0.0, 1.0) + (offs[2] - offset) / span;
    float areaRatio = abs(dx.x * dz.y - dx.y * dz.x);
    float gain = clamp(1.0 / max(areaRatio, 0.30), 0.40, 3.3);
    return vec3(mix(1.0, gain, depthMask));
}

#endif
