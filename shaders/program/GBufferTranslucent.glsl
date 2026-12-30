// Forward LabPBR shading for translucent terrain and entities.
// Writes separable layers resolved in composite TAA so opaque speculars behind glass are preserved:
//   colortex6.rgb = reflected + in-scattered + emitted radiance, .a = layer opacity (1 - luma(T))
//   colortex7.rgb = per-channel transmittance (multiplicative blend, clear = 1)
//   colortex8.rg  = split depth of the world layer before first-person translucents draw
// - Water: multi-octave anisotropic swells + wave relief parallax, crisp liquid Fresnel & Snell's window,
//   analytical Beer-Lambert water fog & directional scattering.
// - Glass/Ice: smooth dielectric Fresnel, colored transmittance, diffuse frame/frost lighting.
// - Air-side reflections use volume visibility in range. Screen hits can fill a grid exit.
#ifndef TRANSLUCENT_ENTITY
    #define LUMI_LAYER_RAYS
#endif
#include "/fx/lib/WaterSurface.glsl"
#include "/fx/lib/MaterialMaps.glsl"

uniform sampler2D gtexture;
uniform sampler2D normals;
uniform sampler2D specular;

in vec2  vTexCoord;
in vec4  vColor;
in vec3  vGeoNormal;
in vec4  vTangent;
in vec3  vWorldPos;
in float vSkyLight;
#ifdef TRANSLUCENT_ENTITY
    const float vBlockEmit = 0.0;
    const int vMatId = 0;
    /* RENDERTARGETS: 6,7 */
#else
    in float vBlockEmit;
    flat in int vMatId;
    /* RENDERTARGETS: 6,7,8 */
#endif
layout(location = 0) out vec4 radianceOut;
layout(location = 1) out vec4 transmitOut;
#ifndef TRANSLUCENT_ENTITY
layout(location = 2) out vec2 layerDepthOut;
#endif

void main() {
    #ifndef TRANSLUCENT_ENTITY
        float waveDetail;
        vec3 waveSurface = waterSamplePosition(vWorldPos, waveDetail);
    #endif
    if (renderScaleFactor < 1.0 && any(greaterThanEqual(ivec2(gl_FragCoord.xy), renderRes()))) discard;
    // Keep the atlas footprint for visible fragments at coverage and depth edges.
    vec2 uvDx = dFdx(vTexCoord);
    vec2 uvDy = dFdy(vTexCoord);
    ivec2 fragPx = ivec2(gl_FragCoord.xy);
    float opaqueDepth = texelFetch(depthtex1, fragPx, 0).r;
    #ifndef TRANSLUCENT_ENTITY
        // depthtex1 is the opaque depth captured before translucent terrain starts.
        if (gl_FragCoord.z > opaqueDepth) discard;
        bool isWater = (vMatId == 1);
    #else
        const bool isWater = false;
    #endif
    // Water uses biome tint and procedural waves; its animated base sprite supplies no coverage or color.
    vec4 tex = isWater ? vec4(vColor.rgb, 1.0) : textureGrad(gtexture, vTexCoord, uvDx, uvDy) * vColor;
    #ifdef TRANSLUCENT_ENTITY
        if (tex.a <= 1.0 / 255.0) discard;
    #else
        if (vMatId == 0 && tex.a < 0.01) discard;
    #endif

    vec2 res = screenSize();
    vec2 uv = gl_FragCoord.xy / res;

    vec3 geoN = normalize(vGeoNormal);
    if (!gl_FrontFacing) geoN = -geoN;
    vec3 eyePos = gbufferModelViewInverse[3].xyz;
    vec3 V = normalize(eyePos - vWorldPos);
    if (dot(geoN, V) < 0.0) geoN = -geoN;
    vec3 viewPos = (gbufferModelView * vec4(vWorldPos, 1.0)).xyz;
    float camDist = length(viewPos);

    // ---- Opaque background thickness along the view ray ----
    float thickness = -1.0; // No opaque receiver.
    if (opaqueDepth < 0.999999) {
        vec3 opaqueView = screenToView(vec3(uv, opaqueDepth));
        thickness = max(distance(opaqueView, viewPos), 0.0);
    }
    #ifdef LOD_MOD_ACTIVE
        else {
            vec3 lodView;
            if (distantViewAt(LOD_DEPTH_OPAQUE, fragPx, lodView)) {
                if (viewPos.z < lodView.z) discard;
                thickness = max(length(lodView) - camDist, 0.0);
            }
        }
    #endif

    // ---- Material parameters ----
    #ifdef TRANSLUCENT_ENTITY
        const bool viewFromInside = false;
        float f0Raw = 0.04;
        float roughness = 0.92;
    #else
        bool viewFromInside = isWater && (isEyeInWater == 1);
        float f0Raw = isWater ? 0.02 : 0.04;
        float roughness = isWater ? 0.018 : ((vMatId == 2 && tex.a > 0.55 && tex.a < 0.9) ? 0.08 : 0.02);
    #endif
    vec3 albedo = srgbToLinear(tex.rgb);
    float pbrEmission = 0.0;
    float sss = 0.0;
    vec3 N;
    float ao = 1.0;

    #ifndef TRANSLUCENT_ENTITY
    if (isWater) {
        N = waterSurfaceNormal(waveSurface, geoN, V, waveDetail);
    } else
    #endif
    {
        vec4 normTex = textureGrad(normals, vTexCoord, uvDx, uvDy);
        N = applyLabPBRNormal(geoN, vTangent, normTex.rg);
        ao = labPBRMaterialAO(normTex);
        vec4 specTex = sampleLabPBRSpec(specular, vTexCoord, uvDx, uvDy);
        if (maxOf(specTex.rgb) > 0.0 || (specTex.a > 0.0 && specTex.a < 1.0)) {
            float porosity;
            decodeLabPBR(specTex, roughness, f0Raw, porosity, sss, pbrEmission);
        }
    }
    if (!isWater && dot(N, V) < 0.02) N = normalize(N + V * (0.02 - dot(N, V)));
    float NdotV = saturate(dot(N, V));
    vec3 F0 = evalLabPBRF0(f0Raw, albedo);
    bool metal = isLabPBRMetal(f0Raw);

    vec3 surfaceFresnel = fresnelSchlick(F0, NdotV);
    vec3 transmittedFraction = metal ? vec3(0.0) : (1.0 - surfaceFresnel);

    // ---- Lighting environment ----
    vec3 lightDir = getShadowLightDir();
    vec3 directCol = getDirectLightColor();
    #ifdef LUMITHOS_OVERWORLD
        #ifdef SPECULAR_REFLECTIONS
            // Water and mirror-smooth glass already reflect the real sky disc via reflectionSky.
            bool analyticGlint = !viewFromInside && !isWater && !usesMirrorDirection(roughness);
        #else
            bool analyticGlint = !viewFromInside;
        #endif
    #else
        bool analyticGlint = false;
    #endif
    vec3 sunVis = (!isWater || analyticGlint) && maxOf(directCol) > 1e-4 && dot(geoN, lightDir) > 0.0
        ? sampleShadowPCSS(vWorldPos, geoN, stbn2D(fragPx, frameCounter, 13u).x)
        : vec3(0.0);
    #if defined(VOLUMETRIC_CLOUDS) && defined(CLOUD_SHADOWS)
        if (maxOf(sunVis) > 1e-4) {
            sunVis *= evalCloudShadow(vWorldPos, lightDir);
        }
    #endif

    // Water above and below the surface, glass and entities share one ray
    // loop. Only non-water materials need diffuse ambient and a rough lobe.
    float traceWeight = specularTraceWeight(roughness, metal);
    bool doAirTrace = false;
    vec3 airR = vec3(0.0);
    vec3 airWeight = vec3(0.0);
    #ifdef SPECULAR_REFLECTIONS
        if (!viewFromInside && traceWeight > 0.0) {
            vec3 H;
            airR = sampleReflectionDirection(V, N, roughness, fragPx, frameCounter, H);
            float reflNdotL = dot(N, airR);
            if (min(dot(geoN, airR), reflNdotL) > 1e-4) {
                doAirTrace = true;
                airWeight = isWater ? surfaceFresnel : fresnelSchlick(F0, saturate(dot(V, H)));
                if (roughness >= 0.08) {
                    airWeight *= smithGGX_G2OverG1(max(dot(N, V), 1e-4), reflNdotL, max(roughness * roughness, 0.002));
                }
            }
        }
    #endif

    // A submerged interface has an internal ray and, unless totally reflected, one air ray.
    // Only the air ray can see the sky. It is always last, as on glass and above-water surfaces.
    #ifndef TRANSLUCENT_ENTITY
        WaterMedium insideMedium = WaterMedium(vec3(0.0), vec3(0.0), vec3(0.0), vec3(0.0), 0.0);
        float snellF = 0.0;
        if (viewFromInside) {
            insideMedium = cameraWaterMedium();
            snellF = evalSnellInternalFresnel(saturate(dot(V, N)));
        }
        int rayCount = viewFromInside ? (snellF < 1.0 ? 2 : 1) : (doAirTrace ? 1 : 0);
    #else
        int rayCount = doAirTrace ? 1 : 0;
    #endif
    vec3 rayResult = vec3(0.0);
    vec3 airDirection = vec3(0.0);
    vec3 screenAir = vec3(0.0), voxelAir = vec3(0.0), airSky = vec3(0.0);
    float airScreenWeight = 0.0;
    for (int rayIdx = 0; rayIdx < rayCount; ++rayIdx) {
        #ifndef TRANSLUCENT_ENTITY
            bool submergedRay = viewFromInside && (rayIdx == 0);
            vec3 dir = viewFromInside
                ? (submergedRay ? reflect(-V, N) : refract(-V, N, WATER_IOR))
                : airR;
            vec3 side = submergedRay ? geoN : -geoN;
            vec3 worldStart = viewFromInside
                ? (vWorldPos + 0.04 * side)
                : makeCornerSafeRayOrigin(vWorldPos, geoN, V, camDist);
            vec3 ssrOrigin = viewFromInside
                ? (gbufferModelView * vec4(worldStart, 1.0)).xyz
                : (viewPos + mat3(gbufferModelView) * geoN * 0.04);
        #else
            vec3 dir = airR;
            vec3 worldStart = makeCornerSafeRayOrigin(vWorldPos, geoN, V, camDist);
            vec3 ssrOrigin = viewPos + mat3(gbufferModelView) * geoN * 0.04;
        #endif

        vec3 screenColor = vec3(0.0);
        float screenWeight = 0.0, screenDist = 0.0;
        #if defined(SPECULAR_REFLECTIONS) && defined(SPECULAR_SSR)
            // Underwater rays depend on screen-space water exits. For air
            // rays the volume resolves directional hits including the suffix.
            bool useScreen = viewFromInside || isWater || roughness >= 0.25;
            #ifndef TRANSLUCENT_ENTITY
                bool volumeFirst = useScreen && !viewFromInside && inVoxelBounds(worldToVoxelCell(worldStart));
            #else
                const bool volumeFirst = false;
            #endif
            if (useScreen && !volumeFirst) {
                screenWeight = traceTranslucentSSR(ssrOrigin, mat3(gbufferModelView) * dir, true, screenColor, screenDist);
            }
        #elif !defined(TRANSLUCENT_ENTITY)
            if (viewFromInside) {
                vec2 hitUV;
                if (waterBoundaryReceiver(ssrOrigin, dir, -side, 12.0, hitUV, screenDist)) {
                    screenColor = texelFetch(colortex0, ivec2(hitUV * screenSize()), 0).rgb;
                    screenWeight = 1.0;
                }
            }
        #endif
        #ifndef TRANSLUCENT_ENTITY
            if (submergedRay && screenWeight > 0.0) {
                screenColor = immersedRayColor(screenColor, vWorldPos, dir, screenDist, insideMedium);
            }
        #endif

        vec3 local = vec3(0.0), skyThroughput = vec3(0.0);
        float hitDist = deepWaterDistance;
        if (screenWeight < 1.0) {
            skyThroughput = vec3(1.0);
            #ifdef SPECULAR_REFLECTIONS
                bool runVoxel = !viewFromInside || inVoxelBounds(worldToVoxelCell(worldStart));
                if (runVoxel) {
                    uint entityPose;
                    float rayRough = viewFromInside ? 0.018 : roughness;
                    local = traceVoxelReflection(worldStart, dir, rayRough, fragPx, hitDist, entityPose, skyThroughput);
                    #ifdef SPECULAR_SSR
                        // Only an exit from the first segment exposes distant
                        // receivers. A black hit or a cache value is resolved.
                        if (volumeFirst && hitDist >= 65504.0) {
                            screenWeight = traceTranslucentSSR(ssrOrigin, mat3(gbufferModelView) * dir, true, screenColor, screenDist);
                            screenColor *= skyThroughput;
                        }
                    #endif
                    if (viewFromInside && (hitDist <= 0.0 || hitDist >= 65504.0)) hitDist = deepWaterDistance;
                }
            #endif
        }
        #ifndef TRANSLUCENT_ENTITY
            if (submergedRay) {
                if (screenWeight < 1.0) local = immersedRayColor(local, vWorldPos, dir, hitDist, insideMedium);
                rayResult = screenWeight < 1.0 ? mix(local, screenColor, screenWeight) : screenColor;
                continue;
            }
        #endif
        airDirection = dir;
        voxelAir = local;
        airSky = skyThroughput;
        screenAir = screenColor;
        airScreenWeight = screenWeight;
    }

    vec3 unresolved = vec3(0.0);
    if (maxOf(airSky) > 0.0) {
        bool mirrorSky = viewFromInside || isWater || usesMirrorDirection(roughness);
        voxelAir += translucentReflectionSky(airDirection, mirrorSky, reflectionSkyVisibility(vSkyLight),
            airSky, airScreenWeight, unresolved);
    }
    vec3 airColor = airScreenWeight < 1.0 ? mix(voxelAir, screenAir, airScreenWeight) : screenAir;
    #ifndef TRANSLUCENT_ENTITY
        if (viewFromInside) {
            if (snellF < 1.0) rayResult = mix(airColor, rayResult, snellF);
        } else
    #endif
    {
        rayResult = airColor;
    }
    #ifndef TRANSLUCENT_ENTITY
        if (isWater && !viewFromInside) {
            #ifdef SPECULAR_REFLECTIONS
                if (!doAirTrace) unresolved = vec3(1.0);
            #else
                unresolved = vec3(1.0 - reflectionSkyVisibility(vSkyLight));
            #endif
        }
    #endif
    // The same irradiance lookup fills unresolved water and lights glass.
    bool needsLocal = !isWater || (!viewFromInside && maxOf(unresolved) > 0.0);
    vec3 rcUp = needsLocal ? readRadianceCache(vWorldPos + geoN * 0.3, geoN) : vec3(0.0);
    vec3 ambient = vec3(0.0);
    vec3 env = vec3(0.0);
    if (!isWater) {
        float skyFactor = smoothstep(0.35, 0.95, vSkyLight);
        vec3 skyDirAmb = ambientReflectionSky(geoN, vSkyLight);
        ambient = luma(rcUp) > 1e-5 ? mix(rcUp, max(rcUp, skyDirAmb), skyFactor) : skyDirAmb;
        env = evalEnvBRDF(F0, NdotV, roughness) * ambient;
    }
    #ifdef SPECULAR_REFLECTIONS
        vec3 reflected = env * (1.0 - traceWeight);
        if (doAirTrace) {
            reflected = mix(env, clamp(rayResult, vec3(0.0), vec3(roughness < 0.12 ? 32.0 : 12.0)) * airWeight, traceWeight);
        }
    #else
        vec3 reflected = isWater ? surfaceFresnel * ambientReflectionSky(geoN, vSkyLight) : env;
    #endif

    // ---- GGX sun glint (Height-Correlated Smith) ----
    vec3 sunSpec = vec3(0.0);
    float NdotL = dot(N, lightDir);
    if (analyticGlint && NdotL > 0.0 && dot(geoN, lightDir) > 0.0 && maxOf(sunVis) > 0.0) {
        sunSpec = directCol * sunVis * translucentSunGlint(N, V, lightDir, F0, roughness, isWater);
    }

    vec3 L = vec3(0.0);
    vec3 T = vec3(1.0);
    float emissionWeight = 1.0;

    #ifndef TRANSLUCENT_ENTITY
    if (isWater) {
        if (!viewFromInside) {
            waterLookingIn(vWorldPos, -V, thickness, waterMedium(vColor.rgb, vSkyLight), T, L);
            composeWaterReflection(T, L, surfaceFresnel, reflected + sunSpec, unresolved, rcUp);
        } else {
            float depth = geoN.y < -0.5 ? max(vWorldPos.y - eyePos.y, 0.0) : 0.0;
            vec3 wT, wL;
            waterSegment(eyePos, -V, camDist, depth, insideMedium, wT, wL);
            L = rayResult * wT + wL;
            T = vec3(0.0); // Both directions at the interface are already accounted for.
        }
    } else
    #endif
    {
        float coverage = saturate(tex.a);
        vec3 surfaceLit = albedo * (INV_PI * directCol * sunVis * max(NdotL, 0.0) + ambient * ao);
        #ifdef TRANSLUCENT_ENTITY
            surfaceLit += evalMaterialSubsurface(vWorldPos, geoN, lightDir, V, directCol, albedo, sss, false,
                                                 stbn2D(fragPx, frameCounter, 8u).x);
            // Entity alpha covers the whole shaded surface, including reflection and emission.
            L = coverage * (transmittedFraction * surfaceLit + reflected + sunSpec);
            T = vec3(1.0 - coverage);
            emissionWeight = coverage;
        #else
            float diffuseOpacity = smoothstep(0.62, 0.98, coverage);
            vec3 glassT = evalGlassTransmittance(tex.rgb, coverage);
            L = transmittedFraction * diffuseOpacity * surfaceLit + reflected + sunSpec;
            T = transmittedFraction * (1.0 - diffuseOpacity) * glassT;
        #endif
    }

    float emission = surfaceEmission(pbrEmission, vBlockEmit * tex.a, f0Raw, albedo);
    L += albedo * (emission * EMISSIVE_SCALE * emissionWeight);
    L = max(L, vec3(0.0));
    T = clamp(T, vec3(0.0), vec3(1.0));
    if (isEyeInWater == 1 && !isWater) immerseWaterLayer(viewPos, T, L);

    // Exact algebraically non-double-fogging Aerial Perspective for distant oceans & translucents:
    // since opaque background `bg` already carries T_ap + L_ap, writing L' = L*T_ap + L_ap*(1 - T)
    // yields bg_fogged * T + L' == (bg * T + L) * T_ap + L_ap identically!
    if (!viewFromInside && isEyeInWater == 0) {
        vec3 apTrans, apInscatter;
        evalAerialPerspective(vWorldPos, -V, vSkyLight, apTrans, apInscatter);
        L = layerAerialPerspective(L, T, apTrans, apInscatter);
    }
    if (any(isnan(L)) || any(isinf(L))) L = vec3(0.0);

    radianceOut = packLayerRadiance(L, T);
    // Multiplication preserves the water claim through glass, rain and particles.
    // At resolve this pixel can then choose just one representation of the fluid.
    transmitOut = vec4(T, isWater ? 0.0 : 1.0);
    #ifndef TRANSLUCENT_ENTITY
        // Split depth so a half-float target can still distinguish distant surfaces.
        layerDepthOut = packLayerDepth(gl_FragCoord.z);
    #endif
}
