#ifndef LIB_TERRAIN_FOG_GLSL
#define LIB_TERRAIN_FOG_GLSL
#include "/fx/lib/TerrainGrid.glsl"

#ifdef TERRAIN_FOG
#include "/fx/lib/SkyShadow.glsl"
#include "/fx/lib/RasterLighting.glsl"

#ifdef LUMI_FOG_TERRAIN_GRID
// Sample the per-column terrain valley fog layer solved by deferred13_a.
// Returns the local valley extinction and outputs the smoothed ground Y (camera-relative)
// plus ground coverage weight in [0, 1] for anchoring the atmospheric haze baseline.
float sampleValleyMedium(vec3 relPos, out float groundRelY, out float groundWeight) {
    groundRelY = ATMO_SEA_LEVEL_Y - cameraPosition.y;
    groundWeight = 0.0;
    vec2 grid = fogGridPosition(relPos.xz) - 0.5;
    ivec2 i = ivec2(floor(grid));
    if (any(lessThan(i, ivec2(0))) || any(greaterThanEqual(i, ivec2(fogGridSide - 1)))) return 0.0;
    vec2 f = fract(grid);
    int k = fogCellIndex(i);
    vec4 field = mix(mix(readFogLayer(k), readFogLayer(k + 1), f.x),
                     mix(readFogLayer(k + fogGridSide), readFogLayer(k + fogGridSide + 1), f.x), f.y);
    if (field.w < 0.01) return 0.0;
    groundRelY = field.x / field.w;
    groundWeight = saturate(field.w);
    if (field.z <= 0.0) return 0.0;
    float h = relPos.y - groundRelY;
    float top = max(field.y / field.w, 0.01);
    return field.z * smoothstep(-0.35, 0.85, h) * (1.0 - smoothstep(0.18, 1.0, h / top));
}
#endif

// 2x2 bilinear shadow visibility with stained-glass tinting and smooth shadow-edge fade.
vec3 fogShadowVisibility(vec3 relPos, vec3 rawShadowClip, float distFromCam, vec3 lightDir, float bias, float invShadowRes) {
    vec3 vis = vec3(1.0);
    if (distFromCam < shadowDistance) {
        vec3 sp = vec3(distortShadowXY(rawShadowClip.xy), rawShadowClip.z * 0.5) * 0.5 + 0.5;
        float coverage = 1.0 - smoothstep(0.45, 0.5, maxOf(abs(sp - 0.5)));
        coverage *= 1.0 - smoothstep(0.85 * shadowDistance, shadowDistance, distFromCam);
        if (coverage > 0.0) {
            float ref = sp.z - bias;
            vec2 p = sp.xy * float(shadowMapResolution) - 0.5;
            vec2 f = fract(p);
            vec2 gatherUV = (floor(p) + 1.0) * invShadowRes;
            vec4 opaque4 = textureGather(shadowtex1, gatherUV, 0);
            vec4 lit4 = step(vec4(ref), opaque4);
            float opaqueVis = mix(mix(lit4.w, lit4.z, f.x), mix(lit4.x, lit4.y, f.x), f.y);
            vec3 shadowCol = vec3(opaqueVis);
            if (opaqueVis > 1e-4) {
                vec4 all4 = textureGather(shadowtex0, gatherUV, 0);
                if (any(lessThan(all4, vec4(ref)))) {
                    vec4 sc = textureLod(shadowcolor0, sp.xy, 0.0);
                    // Water is tagged with alpha == 0.0; only stained glass tints air light shafts.
                    if (sc.a >= 0.05) {
                        vec4 hitTrans4 = step(all4, vec4(ref)) * lit4;
                        float transCov = mix(mix(hitTrans4.w, hitTrans4.z, f.x), mix(hitTrans4.x, hitTrans4.y, f.x), f.y);
                        vec3 tint = evalGlassTransmittance(sc.rgb, sc.a);
                        shadowCol = mix(shadowCol, tint * opaqueVis, saturate(transCov / max(opaqueVis, 1e-4)));
                    }
                }
            }
            vis = mix(vec3(1.0), shadowCol, coverage);
        }
    }
    #if defined(VOLUMETRIC_CLOUDS) && defined(CLOUD_SHADOWS)
        vis *= evalCloudShadow(relPos, lightDir);
    #endif
    return vis;
}

float maxVolumetricFogDistance() {
    #ifdef LOD_MOD_ACTIVE
        return clamp(lodFarPlane(), 256.0, 768.0);
    #else
        return clamp(far * 1.25, 192.0, 384.0);
    #endif
}

// Volumetric air fog with smooth light shafts on both full- and half-resolution paths.
// Combines the optional terrain-following valley fog field with an exponential boundary-layer
// aerosol profile following a natural diurnal radiation-fog rhythm (peaking pre-dawn
// through early morning, clearing by midday, light haze at sunset) while strictly
// stopping at water surfaces (never bleeding underwater).
void applyVolumetricFog(inout vec3 color, vec3 rayDir, float startDist, float endDist, ivec2 px,
                        out float appliedTrans) {
    appliedTrans = 1.0;
    if (isEyeInWater != 0) return;
    float segLen = endDist - startDist;
    if (segLen <= 0.02) return;

    vec3 lightDir = getShadowLightDir();
    vec3 directCol = getDirectLightColor();
    bool hasDirect = maxOf(directCol) > 1e-5;

    float eyeSky = saturate(float(eyeBrightnessSmooth.y) / 240.0);
    float eyeSkySmooth = eyeSky * eyeSky * (3.0 - 2.0 * eyeSky);

    // Natural diurnal aerosol rhythm: peaks from pre-dawn through early morning (~04:00-07:00),
    // clears to crisp dry air through afternoon (~12:00-15:00), adds a lighter evening haze at
    // sunset (~18:00), and stays elevated in rain/wetness.
    float moist = max(rainStrength, wetness);
    vec2 diurnal = fogDiurnalFactors();
    float clearHaze = 0.00028 + 0.00122 * diurnal.x + 0.00048 * diurnal.y;
    float hazeBase = float(FOG_DENSITY) * mix(clearHaze, 0.0022, moist);
    const float hazeScaleHeight = 38.0;

    // Dual-lobe Henyey-Greenstein phase: crisp forward Mie shafts + subtle isotropic fill.
    float VdotL = dot(rayDir, lightDir);
    float directPhase = atmoHGPhase(VdotL, 0.62) * 0.78 + 0.22 * (0.25 * INV_PI);

    #ifdef TAA_ENABLED
        const int steps = 10;
        float noise = sampleBlueNoiseRG(px, frameCounter).x;
    #else
        const int steps = 14;
        float noise = (float(bayer256(px)) + 0.5) * (1.0 / 256.0);
    #endif
    const float invSteps = 1.0 / float(steps);

    vec3 eyePos = gbufferModelViewInverse[3].xyz;
    vec3 shadowOrigin = (shadowProjection * (shadowModelView * vec4(eyePos, 1.0))).xyz;
    vec3 shadowRayDir = mat3(shadowProjection) * (mat3(shadowModelView) * rayDir);
    float shadowBias = max(0.015 * shadowScreenZPerBlock(), 2e-5);
    float invShadowRes = 1.0 / float(shadowMapResolution);
    float maxFogDist = maxVolumetricFogDistance();
    float defaultBaseRelY = ATMO_SEA_LEVEL_Y - cameraPosition.y;
    float sunHeightCos = max(lightDir.y, 0.16);

    float transmittance = 1.0;
    float ambientIntegral = 0.0;
    vec3 directIntegral = vec3(0.0);

    for (int i = 0; i < steps; ++i) {
        // Quadratic near-focused sampling with exact analytic Jacobian (integral of 0.25 + 1.5*u over [0,1] == 1).
        float u = (float(i) + noise) * invSteps;
        float t = startDist + segLen * (0.25 * u + 0.75 * u * u);
        float ds = segLen * (0.25 + 1.5 * u) * invSteps;

        vec3 relPos = eyePos + rayDir * t;
        #ifdef LUMI_FOG_TERRAIN_GRID
            float groundRelY, groundWeight;
            float valleySigma = sampleValleyMedium(relPos, groundRelY, groundWeight)
                              * (1.0 - smoothstep(188.0, fogRange, t));
            float baseRelY = mix(defaultBaseRelY, groundRelY, groundWeight);
        #else
            const float valleySigma = 0.0;
            float baseRelY = defaultBaseRelY;
        #endif
        float heightAboveBase = max(relPos.y - baseRelY, 0.0);
        float hazeSigma = hazeBase * exp(-heightAboveBase / hazeScaleHeight)
                        * (1.0 - smoothstep(endDist * 0.85, maxFogDist, t));

        float sigma = valleySigma + hazeSigma;
        if (sigma <= 1e-6) continue;

        float stepTrans = exp(-sigma * ds);
        float scatterWeight = transmittance * (1.0 - stepTrans);
        ambientIntegral += scatterWeight;

        if (hasDirect && scatterWeight > 1e-6) {
            // Closed-form optical depth along the upward sun ray through the exponential haze + valley layer.
            float sunOpticalDepth = (hazeSigma * hazeScaleHeight) / sunHeightCos + valleySigma * 8.0;
            float sunSelfTrans = exp(-sunOpticalDepth);
            vec3 vis = fogShadowVisibility(relPos, shadowOrigin + shadowRayDir * t, t, lightDir, shadowBias, invShadowRes);
            directIntegral += vis * (scatterWeight * sunSelfTrans);
        }

        transmittance *= stepTrans;
        if (transmittance < 0.005) break;
    }

    // Ambient fog radiance follows the precomputed sky hemisphere; direct shafts remain visible
    // even when viewing sunlit openings from inside shaded arches or caves.
    vec3 skyAmbient = texelFetch(handSkyIrradianceTex, ivec2(2, 1), 0).rgb * (INV_PI * 0.85);
    float weatherSunFade = 1.0 - smoothstep(0.35, 1.0, rainStrength) * 0.85;
    vec3 inScatterAmbient = skyAmbient * (ambientIntegral * eyeSkySmooth);
    vec3 inScatterDirect  = directCol * directIntegral * (directPhase * 1.15 * weatherSunFade);

    appliedTrans = mix(1.0, transmittance, eyeSkySmooth);
    color = color * appliedTrans + inScatterAmbient + inScatterDirect;
}

void applyVolumetricFog(inout vec3 color, vec3 rayDir, float startDist, float endDist, ivec2 px) {
    float unusedTransmission;
    applyVolumetricFog(color, rayDir, startDist, endDist, px, unusedTransmission);
}
#endif
#endif
