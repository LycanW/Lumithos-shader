#ifndef LIB_CLOUDS_GLSL
#define LIB_CLOUDS_GLSL

#include "/lib/Atmosphere.glsl"

#ifdef VOLUMETRIC_CLOUDS

// ============================================================================
// Single-Layer Soft-Pillowy 3D Rounded-SDF Volumetric Blocky Clouds:
// - Pure analytical 3D Euclidean rounded-extrusion SDF over a C2 quintic-
//   filtered 257x257 periodic cloud atlas with generous horizontal corner
//   fillets and pillowy vertical rounding (zero sharp Lego edges, zero noise).
// - True volumetric Beer-Lambert chord transmittance along grazing bevels
//   softens every silhouette edge into airy vapor rather than hard cutouts.
// - Participating-medium volumetric shading: continuous vertical depth +
//   Gaussian-field Beer-Lambert dual-lobe optical depth + normalized
//   Cornette-Shanks Mie silver/golden lining + Hillaire 2020 sky ambient +
//   exponential aerial perspective (no harsh solid-surface plastic creases).
// - Exact 1-to-1 aligned Gaussian-penumbra ground & water cloud shadows.
// ============================================================================

const ivec2 CLOUD_SKY_RES     = ivec2(128, 64);
const float CLOUD_CELL_SIZE   = 15.0;   // Horizontal grid voxel width (256 * 15 = 3840 exact wrap)
const float CLOUD_FILTER_GAIN = 2.15;   // Smooth C2 quintic transition -> soft pillowy horizontal corners
const float CLOUD_BEVEL_R     = 3.4;    // Generous pillowy quarter-round vertical bevel radius (blocks)
const float CLOUD_MAX_DIST_XZ = 3500.0; // Horizon dissolve cutoff radius (blocks)

float cloudHalfThickness() {
    return mix(4.4, 5.4, rainStrength); // Sleek ~8.8-block marshmallow slab (10.8 in rain)
}

float cloudBaseAltitude() {
    return float(CLOUD_ALTITUDE) - cloudHalfThickness();
}

vec3 cloudWorldOrigin() {
    // 3840 = 256 * 15: exact integer multiple of the 256-cell atlas -> zero wrap seam anywhere.
    ivec3 wrapped = cameraPositionInt - (cameraPositionInt / 3840) * 3840;
    return vec3(wrapped) + cameraPositionFract;
}

vec2 cloudWindOffset() {
    return frameTimeCounter * vec2(1.8, 0.55);
}

// Seamless periodic UV mapping onto the 257x257 border-padded cloud atlas (texel centers [0.5, 256.5]/257).
vec2 cloudCellToAtlasUV(vec2 cellPos) {
    vec2 wrapped = fract(cellPos * (1.0 / 256.0)) * 256.0;
    return (wrapped + 0.5) * (1.0 / 257.0);
}

// C2-continuous quintic step-filtered occupancy in [0, 1] over the binary grid.
float sampleQuinticOccupancy(vec2 cellPos) {
    vec2 i = floor(cellPos);
    vec2 f = fract(cellPos);
    vec2 s = clamp((f - 0.5) * CLOUD_FILTER_GAIN + 0.5, 0.0, 1.0);
    vec2 q = s * s * s * (s * (s * 6.0 - 15.0) + 10.0);
    vec2 masks = textureLod(colortex11, cloudCellToAtlasUV(i + q), 0.0).rg;
    return mix(masks.r, masks.g, rainStrength);
}

// Smooth 5x5 Gaussian pre-filtered cloud occupancy in [0, 1] for optical depth & ground shadows.
float sampleSoftCloudMass(vec2 worldXZ, vec2 wind) {
    vec2 cellPos = (worldXZ + wind) * (1.0 / CLOUD_CELL_SIZE);
    vec2 soft = textureLod(colortex11, cloudCellToAtlasUV(cellPos), 0.0).ba;
    return mix(soft.x, soft.y, rainStrength);
}

// True 3D Euclidean rounded-extrusion SDF (in world blocks; < 0 inside cloud, = 0 on pillowy surface).
float evalCloudSDF(vec3 worldPos, float cloudAlt, float halfH, vec2 wind) {
    vec2 cellPos = (worldPos.xz + wind) * (1.0 / CLOUD_CELL_SIZE);
    float occ2D = sampleQuinticOccupancy(cellPos);
    const float edgeSpan = CLOUD_CELL_SIZE / CLOUD_FILTER_GAIN;
    float sdXZ = (0.5 - occ2D) * edgeSpan;
    float bevel = min(CLOUD_BEVEL_R, halfH - 0.25);
    float sdY   = abs(worldPos.y - cloudAlt) - (halfH - bevel);

    vec2 w = vec2(sdXZ + bevel, sdY);
    return min(max(w.x, w.y), 0.0) + length(max(w, 0.0)) - bevel;
}

// Normalized Cornette-Shanks Mie phase (1.0 at 90 degrees so side-lit clouds stay balanced).
float cloudMiePhaseNorm(float cosTheta, float g) {
    float g2 = g * g;
    float denom = max(1.0 + g2 - 2.0 * g * cosTheta, 1e-4);
    float p = (1.0 + cosTheta * cosTheta) / (denom * sqrt(denom));
    float p90 = 1.0 / pow(1.0 + g2, 1.5);
    return p / max(p90, 1e-5);
}

// Smooth 3-tap Beer-Lambert optical depth along `lightDir` using the pre-blurred Gaussian cloud field.
// Evaluates both near-rim self-shadowing (gives luminous glowing sunlit edges) and deeper core depth.
float evalLightOpticalDepth(vec3 hitPos, vec3 lightDir, float cloudAlt, float halfH, vec2 wind) {
    float topY = cloudAlt + halfH;
    float botY = cloudAlt - halfH;
    const float tapDists[3] = float[3](4.5, 13.0, 32.0);
    const float tapWts[3]   = float[3](0.48, 0.34, 0.18);

    float od = 0.0;
    for (int i = 0; i < 3; ++i) {
        vec3 sp = hitPos + lightDir * tapDists[i];
        if (sp.y >= topY) break;
        if (sp.y <= botY - 0.5) continue;
        float vertWeight = saturate((topY - sp.y) / max(halfH * 2.0, 1.0));
        od += sampleSoftCloudMass(sp.xz, wind) * (0.35 + 0.65 * vertWeight) * tapWts[i];
    }
    return od;
}

// Single-layer soft-pillowy 3D rounded-SDF volumetric blocky cloud evaluation.
// Returns vec4(inscatter.rgb, transmittance) where outCol = sceneCol * transmittance + inscatter.
vec4 traceBlockyClouds(vec3 rayDir, float maxDist, int maxStepCap) {
    vec3 camAbs = cloudWorldOrigin();
    vec2 wind   = cloudWindOffset();
    float cloudAlt = float(CLOUD_ALTITUDE);
    float halfH    = cloudHalfThickness();
    float lowerAlt = cloudAlt - halfH;
    float upperAlt = cloudAlt + halfH;

    // Slab intersection [tEnter, tExit] against [lowerAlt, upperAlt].
    float tEnter = 0.0;
    float tExit  = 0.0;
    if (abs(rayDir.y) < 1e-5) {
        if (camAbs.y < lowerAlt || camAbs.y > upperAlt) return vec4(0.0, 0.0, 0.0, 1.0);
        tEnter = 0.0;
        tExit  = CLOUD_MAX_DIST_XZ;
    } else {
        float t0 = (lowerAlt - camAbs.y) / rayDir.y;
        float t1 = (upperAlt - camAbs.y) / rayDir.y;
        tEnter = max(min(t0, t1), 0.0);
        tExit  = max(t0, t1);
        if (tExit <= 0.0 || tEnter >= tExit) return vec4(0.0, 0.0, 0.0, 1.0);
    }

    float horizScale = max(length(rayDir.xz), 1e-4);
    float tMaxHoriz  = CLOUD_MAX_DIST_XZ / horizScale;
    tExit = min(tExit, min(maxDist, tMaxHoriz));
    if (tEnter >= tExit) return vec4(0.0, 0.0, 0.0, 1.0);

    // Deterministic marching + 3-step exact bisection onto the SDF = 0 surface (zero grain/slices).
    float slabDist = tExit - tEnter;
    int stepCount = clamp(int(slabDist * 0.60) + 8, 12, maxStepCap);
    float stepSize = slabDist / float(stepCount);

    bool hit = false;
    float tHit = tEnter;
    float tPrev = tEnter;

    if (evalCloudSDF(camAbs + rayDir * (tEnter + 0.02), cloudAlt, halfH, wind) <= 0.0) {
        hit = true;
        tHit = tEnter + 0.02;
    } else {
        for (int i = 1; i <= stepCount; ++i) {
            float tCurr = tEnter + stepSize * float(i);
            float d = evalCloudSDF(camAbs + rayDir * tCurr, cloudAlt, halfH, wind);
            if (d <= 0.0) {
                float tLo = tPrev;
                float tHi = tCurr;
                for (int b = 0; b < 3; ++b) {
                    float tMid = 0.5 * (tLo + tHi);
                    if (evalCloudSDF(camAbs + rayDir * tMid, cloudAlt, halfH, wind) <= 0.0) {
                        tHi = tMid;
                    } else {
                        tLo = tMid;
                    }
                }
                tHit = tHi;
                hit = true;
                break;
            }
            tPrev = tCurr;
        }
    }

    if (!hit) return vec4(0.0, 0.0, 0.0, 1.0);

    vec3 hitRel = rayDir * tHit;
    float hitDistXZ = length(hitRel.xz);
    if (hitDistXZ >= CLOUD_MAX_DIST_XZ) return vec4(0.0, 0.0, 0.0, 1.0);

    vec3 hitPos = camAbs + hitRel;

    // ---- Volumetric Edge Feathering via 3-Tap Interior Chord Penetration ----
    // Measures how deeply the view ray penetrates inside the rounded SDF beyond `tHit`
    // so grazing bevels and thin rims feather smoothly into airy vapor (no razor-sharp cutouts!).
    float interiorDepth = 0.0;
    const float probeDists[3] = float[3](0.9, 2.4, 4.8);
    for (int k = 0; k < 3; ++k) {
        float tProbe = tHit + probeDists[k];
        if (tProbe >= tExit) break;
        float sd = evalCloudSDF(camAbs + rayDir * tProbe, cloudAlt, halfH, wind);
        interiorDepth += max(-sd, 0.0);
    }
    float edgeSoftness = 1.0 - exp(-interiorDepth * 0.65 - 0.12);

    // ---- Soft Participating-Medium Volumetric Shading (Zero Plastic Box Creases) ----
    vec3 sunDir  = getSunDir();
    vec3 moonDir = -sunDir;
    float cloudR = min(atmoCameraRadius() + 0.45, ATMO_TOP_R - 1.0);

    float sunVis  = smoothstep(-0.07, 0.05, sunDir.y);
    float moonVis = smoothstep(-0.04, 0.08, moonDir.y);
    float rainAtten = mix(1.0, 0.22, rainStrength);

    vec3 sunTrans  = sampleAtmoTransmittance(cloudR, max(sunDir.y, -0.025));
    vec3 moonTrans = sampleAtmoTransmittance(cloudR, max(moonDir.y, 0.0));
    vec3 directSun  = ATMO_SUN_IRRADIANCE  * sunTrans  * (INV_PI * 1.18 * sunVis  * rainAtten);
    vec3 directMoon = ATMO_MOON_IRRADIANCE * moonTrans * (INV_PI * 1.08 * moonVis * rainAtten);

    // Continuous smooth vertical illumination profile inside the pillowy slab (no hard wall crease).
    float h01 = saturate((hitPos.y - lowerAlt) / max(halfH * 2.0, 1.0));
    float heightCurve = smoothstep(0.0, 1.0, h01);

    // Optical depth along active light direction gives soft glowing sunlit rims & rich shaded bellies.
    float sunOD  = (sunVis  > 1e-3) ? evalLightOpticalDepth(hitPos, sunDir,  cloudAlt, halfH, wind) : 0.0;
    float moonOD = (moonVis > 1e-3) ? evalLightOpticalDepth(hitPos, moonDir, cloudAlt, halfH, wind) : 0.0;

    // Dual-lobe multi-scattering Beer-Lambert transmittance.
    float sunBeer  = 0.72 * exp(-sunOD  * 3.4) + 0.28 * exp(-sunOD  * 0.65);
    float moonBeer = 0.72 * exp(-moonOD * 3.4) + 0.28 * exp(-moonOD * 0.65);

    // Thin cloud rims glow brightly while thick flat undersides deepen gracefully into cool sky shadow.
    float rimScatter = mix(0.26 + 0.74 * sunBeer,  1.0, heightCurve * 0.78);
    float moonScatter = mix(0.26 + 0.74 * moonBeer, 1.0, heightCurve * 0.78);

    // Normalized Cornette-Shanks forward Mie halo (dreamy golden/silver rim toward the sun).
    float cosTheta   = dot(rayDir, sunDir);
    float sunsetMask = 1.0 - smoothstep(0.04, 0.35, max(sunDir.y, 0.0));
    float sunPhase   = mix(1.0, cloudMiePhaseNorm(cosTheta,  0.60), (0.16 + 0.26 * sunsetMask) * sunBeer);
    float moonPhase  = mix(1.0, cloudMiePhaseNorm(-cosTheta, 0.60), 0.14 * moonBeer);

    vec3 directLit = directSun  * (rimScatter  * sunPhase  * (0.28 + 0.82 * heightCurve))
                   + directMoon * (moonScatter * moonPhase * (0.28 + 0.82 * heightCurve));

    // Live Hillaire 2020 hemispherical sky ambient (INV_PI matched to terrain diffuse GI).
    vec3 skyUp   = max(textureLod(atmoSkyTex, atmoClampTexelUV(atmoDirToSkyUV(vec3(0.0, 1.0, 0.0), sunDir), ATMO_SKY_RES), 0.0).rgb, vec3(0.0));
    vec3 skyMid  = max(textureLod(atmoSkyTex, atmoClampTexelUV(atmoDirToSkyUV(normalize(vec3(rayDir.x, 0.24, rayDir.z)), sunDir), ATMO_SKY_RES), 0.0).rgb, vec3(0.0));
    vec3 skyView = max(textureLod(atmoSkyTex, atmoClampTexelUV(atmoDirToSkyUV(vec3(rayDir.x, max(rayDir.y, 0.01), rayDir.z), sunDir), ATMO_SKY_RES), 0.0).rgb, vec3(0.0));

    float noonFactor = smoothstep(0.08, 0.50, sunDir.y) * (1.0 - rainStrength);
    vec3 skyAmbTint = mix(mix(skyMid * 0.82 + skyUp * 0.48, skyUp * 1.18, heightCurve * 0.45),
                          mix(skyMid, skyUp, 0.35) * 0.92, rainStrength * 0.75);
    vec3 skyAmb = skyAmbTint * (INV_PI * mix(1.08, 1.32, heightCurve));

    // Soft daytime internal multiple-scattering bounce keeps noon undersides airy cotton-white-blue
    // while keeping sunset undersides rich dusty lavender-indigo and night undersides deep midnight-blue.
    vec3 dayMultiScatter = directSun * (0.26 * noonFactor * mix(0.78, 1.0, heightCurve));

    vec3 cloudRad = directLit + skyAmb + dayMultiScatter;

    // Physical exponential aerial perspective dissolve into live horizon sky.
    float aerialKeep = exp(-hitDistXZ / 1450.0);
    vec3 finalCol = mix(skyView, cloudRad, aerialKeep * 0.80);

    float horizonFade = 1.0 - smoothstep(1600.0, CLOUD_MAX_DIST_XZ, hitDistXZ);
    float alpha = horizonFade * edgeSoftness * mix(0.92, 0.97, rainStrength);

    return vec4(max(finalCol * alpha, vec3(0.0)), saturate(1.0 - alpha));
}

// 1-to-1 aligned soft-penumbra ground & water cloud shadows using the pre-filtered Gaussian field.
float evalCloudShadow(vec3 worldPos, vec3 lightDir) {
    #ifndef CLOUD_SHADOWS
        return 1.0;
    #endif
    if (lightDir.y <= 0.05 || rainStrength >= 0.95) return 1.0;

    float cloudAlt = float(CLOUD_ALTITUDE);
    float surfY = cameraPosition.y + worldPos.y;
    if (surfY >= cloudAlt) return 1.0;

    float t = (cloudAlt - surfY) / max(lightDir.y, 0.08);
    if (t <= 0.0 || t > 2800.0) return 1.0;

    vec3 hitAbs = cloudWorldOrigin() + worldPos + lightDir * t;
    float softMass = sampleSoftCloudMass(hitAbs.xz, cloudWindOffset());
    float shadowMask = smoothstep(0.18, 0.82, softMass);

    float fade = exp(-max(t - 500.0, 0.0) / 900.0) * smoothstep(0.05, 0.18, lightDir.y) * (1.0 - rainStrength);
    return mix(1.0, 0.42, shadowMask * fade);
}

// Upper-hemisphere sky-dome UV mapping for the 128x64 cloud reflection LUT (used by GI, mirrors, water).
vec2 cloudDomeDirToUV(vec3 dir) {
    vec3 d = normalize(dir);
    float elev = asin(clamp(d.y, 0.0, 1.0));
    float v = sqrt(elev * (2.0 / PI));
    float u = atan(d.z, d.x) * (0.5 * INV_PI) + 0.5;
    return vec2(u, v);
}

vec3 cloudDomeUVToDir(vec2 uv) {
    float v = clamp(uv.y, 0.0, 1.0);
    float elev = (v * v) * HALF_PI;
    float phi = (uv.x - 0.5) * TWO_PI;
    float cosE = cos(elev);
    return normalize(vec3(cos(phi) * cosE, sin(elev), sin(phi) * cosE));
}

#endif // VOLUMETRIC_CLOUDS

#endif // LIB_CLOUDS_GLSL
