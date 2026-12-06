#ifndef LIB_WATER_GLSL
#define LIB_WATER_GLSL

#include "/lib/Resources.glsl"

// ============================================================================
// Physical Water Optics: Anisotropic Swells, Wave Parallax, Chromatic Caustics,
// Crystal-Clear Turquoise Beer-Lambert Attenuation & Directional Subsurface Scattering
// ============================================================================

const float WATER_IOR = 1.333;
const vec3  WATER_SCATTER_TINT = vec3(0.10, 0.62, 1.00);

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

float waterWaveFootprint(float pixelWidth, float camDist, float viewCos) {
    // A wave can be resolved on the water while its curvature sends neighbouring
    // rays many texels apart on the reflected shore. For a height wave the
    // curvature scales with frequency squared; camDist / viewCos is the water
    // footprint per radian at grazing incidence.
    float metersPerRadian = camDist / max(viewCos, 0.001);
    float slopeWidth = sqrt(0.02 * float(WAVE_STRENGTH) * metersPerRadian) * smoothstep(12.0, 40.0, camDist);
    return max(pixelWidth, slopeWidth);
}

// Multi-octave anisotropic wind-modulated wave heightfield in [0, 1]:
// - Macro wind envelope creates organic calm + rippled patches across lakes and oceans.
// - Two primary directional swells (one sharp-crested) drive parallax & macro reflections.
// - Filter each octave toward its mean as its noise cells become subpixel.
float evalWaterHeight(vec3 absPos, bool detail, float footprint) {
    float t = frameTimeCounter;
    vec2 drift = vec2(0.38, 0.14) * t;
    vec2 p = absPos.xz - absPos.y * 0.1;

    vec2 windGrid = waterGrid(absPos.xz, mat2(0.08), vec2(1.0));
    float windEnv = mix(waterNoise(windGrid + drift * 0.05), 0.5, smoothstep(0.35, 1.0, footprint * 0.08));
    const mat2 primary = mat2(0.42);
    const mat2 secondary = WATER_ROT_GA * (primary * 1.95);

    float h = 0.0;
    h += mix(waterNoise(waterGrid(p, primary, vec2(1.0, 0.60)) + drift + windEnv * 1.4), 0.5, smoothstep(0.35, 1.0, footprint * 0.42)) * 16.0;
    h += mix(waterCurveTop(waterNoise(waterGrid(p, secondary, vec2(1.0, 0.35)) - drift * 1.15 - windEnv * 1.1)), 0.70, smoothstep(0.35, 1.0, footprint * 0.819)) * 12.0;

    if (detail) {
        float warp = h * 0.065;
        const mat2 detail1 = WATER_ROT_GA * (secondary * 1.75);
        const mat2 detail2 = WATER_ROT_GA * (detail1 * 1.45);
        const mat2 detail3 = WATER_ROT_GA * (detail2 * 1.40);
        vec2 shift = WATER_ROT_GA * (-0.25 * 1.75 * drift);
        vec3 filterWeight = smoothstep(vec3(0.35), vec3(1.0), footprint * vec3(1.433, 2.078, 2.91));
        const vec2 thin = vec2(1.0, 0.45), wide = vec2(1.0, 0.65);
        h += mix(waterNoise(waterGrid(p, detail1, thin) + shift * thin + drift * 1.3 + warp), 0.5, filterWeight.x) * 2.2;
        shift = WATER_ROT_GA * (shift * 1.45);
        h += mix(waterNoise(waterGrid(p, detail2, thin) + shift * thin - drift * 1.5 + warp), 0.5, filterWeight.y);
        shift = WATER_ROT_GA * (shift * 1.40);
        h += mix(waterNoise(waterGrid(p, detail3, wide) + shift * wide + drift * 1.7 + warp), 0.5, filterWeight.z) * 1.1;
    }

    float normH = 1.0 - h * (1.0 / 32.3);
    return normH * (saturate(windEnv * 1.8 - 0.5) * 0.65 + 0.35);
}

// Relief parallax march over the 2-swell water surface for real 3D stereo wave depth.
vec3 evalWaterParallax(vec3 absPos, vec3 viewDirWorld, float NdotU, float footprint, inout float waterThickness) {
    #ifdef WATER_PARALLAX
        float relief = 1.0 - smoothstep(0.25, 1.0, footprint);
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

            for (int i = 0; i < STEPS; ++i) {
                stepVec = stepDir * (float(i) + 0.5);
                h = evalWaterHeight(basePos + stepVec, false, footprint);
                if (h * waveRange > stepVec.y + waveRange) break;
            }
            for (int i = 0; i < REFINES; ++i) {
                stepDir *= 0.5;
                float sgn = (stepVec.y + waveRange > h * waveRange) ? 1.0 : -1.0;
                stepVec += stepDir * sgn;
                h = evalWaterHeight(basePos + stepVec, false, footprint);
            }
            waterThickness = max(waterThickness - relief * (stepVec.y + waveRange * 0.5), 0.0);
            return mix(absPos, basePos + stepVec, relief);
        }
    #endif
    return absPos;
}

vec3 evalWaterNormal(vec3 absPos, vec3 geoN, float camDist, float footprint) {
    if (abs(geoN.y) < 0.5) return geoN;
    float swell = smoothstep(0.8, 2.4, footprint);
    vec3 n = vec3(0.0, 1.0, 0.0);
    if (swell < 1.0) {
        const float eps = 0.09;
        vec3 h;
        for (int i = 0; i < 3; ++i) {
            vec3 offset = vec3(i == 1 ? eps : 0.0, 0.0, i == 2 ? eps : 0.0);
            h[i] = evalWaterHeight(absPos + offset, true, footprint);
        }
        float strength = 2.6 * float(WAVE_STRENGTH);
        vec3 rippleN = normalize(vec3((h.x - h.y) * strength, 1.0, (h.x - h.z) * strength));
        n = mix(rippleN, n, 0.85 * smoothstep(28.0, 128.0, camDist));
    }
    if (swell > 0.0) {
        // Once the ripples are unresolved, retain the slope of long moving
        // swells. Both phases repeat across the world tile.
        const float cycle = 6.2831853;
        const vec2 k0 = (cycle / 128.0) * vec2(1.0, 0.5);
        const vec2 k1 = (cycle / 128.0) * vec2(-0.5, 2.0);
        vec2 phase = vec2(dot(absPos.xz, k0), dot(absPos.xz, k1)) + (cycle * frameTimeCounter) * vec2(-1.0 / 15.0, 1.0 / 12.0);
        vec2 height = vec2(0.064, 0.030) / (1.0 + 4.0 * footprint * footprint * vec2(dot(k0, k0), dot(k1, k1)));
        vec2 gradient = cos(phase) * height * float(WAVE_STRENGTH);
        vec2 slope = -k0 * gradient.x - k1 * gradient.y;
        n = mix(n, vec3(slope.x, 1.0, slope.y), swell);
    }
    return sign(geoN.y) * normalize(n);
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
    vec3 normal = evalWaterNormal(entry, vec3(0.0, 1.0, 0.0), 0.0, 0.0);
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
    entry.xz = seabedAbsPos.xz - refractedWaterOffset(entry, lightDir, depthBelow);

    // Project a small surface patch down to the receiver. For a flat wave
    // field the offsets cancel and its area ratio is exactly one.
    const float span = 0.12;
    vec2 offset = refractedWaterOffset(entry, lightDir, depthBelow);
    vec2 dx = vec2(1.0, 0.0) +
        (refractedWaterOffset(entry + vec3(span, 0.0, 0.0), lightDir, depthBelow) - offset) / span;
    vec2 dz = vec2(0.0, 1.0) +
        (refractedWaterOffset(entry + vec3(0.0, 0.0, span), lightDir, depthBelow) - offset) / span;
    float areaRatio = abs(dx.x * dz.y - dx.y * dz.x);
    float gain = clamp(1.0 / max(areaRatio, 0.30), 0.40, 3.3);
    return vec3(mix(1.0, gain, depthMask));
}

// Crystal-clear Beer-Lambert volume attenuation + sunlit directional turquoise subsurface scattering.
// worldDir points from eye -> surface/pixel.
void evalWaterVolume(float waterDist, vec3 worldDir, vec3 waveN, vec3 lightDir,
                     vec3 directCol, vec3 sunVis, vec3 skyAmbient, float skyLight,
                     vec3 biomeSrgb, bool underwaterCam,
                     out vec3 outTransmittance, out vec3 outInscatter) {
    float d = max(waterDist, 0.0);
    vec3 sigmaT = waterExtinction(biomeSrgb);
    outTransmittance = exp(-sigmaT * d);

    vec3 biomeLin = srgbToLinear(clamp(biomeSrgb, vec3(0.04), vec3(1.0)));
    vec3 biomeChroma = biomeLin / max(maxOf(biomeLin), 1e-3);
    vec3 scatterTint = mix(WATER_SCATTER_TINT, WATER_SCATTER_TINT * biomeChroma, 0.35);

    float VdotL = dot(worldDir, lightDir);
    if (!underwaterCam) {
        // Above-water view: sunlit wave-crest subsurface translucency + deep ocean sapphire ambient.
        float viewCos = saturate(dot(-worldDir, waveN));
        float slopeCrest = saturate((1.0 - abs(waveN.y)) * 8.0);
        float forwardScatter = 0.25 + 1.85 * pow(saturate(VdotL * 0.5 + 0.5), 3.0);
        float crestGlow = (0.35 + 0.65 * slopeCrest) * (0.45 + 0.55 * (1.0 - viewCos)) * forwardScatter;

        vec3 sunTerm = directCol * sunVis * (crestGlow * 0.14);
        vec3 skyTerm = skyAmbient * (0.30 + 0.70 * skyLight) * 0.24;
        outInscatter = (sunTerm + skyTerm) * scatterTint * (1.0 - outTransmittance);
    } else {
        // Submerged underwater camera fog: luminous sunlit forward scatter + clear blue-teal depth falloff.
        float sunPhase = 1.0 / (max(-VdotL, -0.8) * 3.5 + 4.8);
        vec3 sunTerm = directCol * sunVis * (sunPhase * 0.42 * skyLight);
        vec3 skyTerm = skyAmbient * (0.40 + 0.60 * saturate(worldDir.y * 0.5 + 0.5)) * (0.25 + 0.75 * skyLight) * 0.34;
        outInscatter = (sunTerm + skyTerm) * scatterTint * (1.0 - outTransmittance);
    }
}

#endif
