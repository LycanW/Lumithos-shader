#ifdef VSH
#include "/lib/Resources.glsl"

in vec4 at_tangent;
#ifndef TRANSLUCENT_ENTITY
in vec2 mc_Entity;
in vec4 at_midBlock;
uniform int renderStage;
#endif

out vec2  vTexCoord;
out vec4  vColor;
out vec3  vGeoNormal;
out vec4  vTangent;
out vec3  vWorldPos;
out float vSkyLight;
#ifndef TRANSLUCENT_ENTITY
out float vBlockEmit;
flat out int vMatId;
#endif

void main() {
    vec4 viewPos = gl_ModelViewMatrix * gl_Vertex;
    vec4 clipPos = gl_ProjectionMatrix * viewPos;
    gl_Position = applyRenderScaleClip(clipPos, true);

    vWorldPos  = (gbufferModelViewInverse * viewPos).xyz;
    vGeoNormal = normalize(mat3(gbufferModelViewInverse) * normalize(gl_NormalMatrix * gl_Normal));
    vTangent = vec4(mat3(gbufferModelViewInverse) * (gl_NormalMatrix * at_tangent.xyz), at_tangent.w);
    vTexCoord  = (gl_TextureMatrix[0] * gl_MultiTexCoord0).xy;
    vColor     = gl_Color;
    vSkyLight  = saturate((gl_MultiTexCoord1.y - 8.0) / 232.0);

    #ifndef TRANSLUCENT_ENTITY
        if (renderStage == MC_RENDER_STAGE_TERRAIN_TRANSLUCENT) vColor.a = 1.0;
        int id = int(mc_Entity.x + 0.5);
        vMatId = (id == 10001) ? 1 : ((id == 10003) ? 2 : 0);
        // On fluid faces Iris supplies the host block's emission (e.g. waterlogged amethyst).
        vBlockEmit = vMatId == 1 ? 0.0 : saturate(at_midBlock.w / 15.0);
    #endif
}
#endif

#ifdef FSH
// Forward LabPBR shading for translucent terrain and entities.
// Writes separable layers resolved in composite TAA so opaque speculars behind glass are preserved:
//   colortex6.rgb = reflected + in-scattered + emitted radiance, .a = layer opacity (1 - luma(T))
//   colortex7.rgb = per-channel transmittance (multiplicative blend, clear = 1)
//   colortex8.rg  = split depth of the world layer before first-person translucents draw
// - Water: multi-octave anisotropic swells + wave relief parallax, crisp liquid Fresnel & Snell's window,
//   analytical Beer-Lambert water fog & directional scattering.
// - Glass/Ice: smooth dielectric Fresnel, colored transmittance, diffuse frame/frost lighting.
// - Reflections: current-frame SSR when enabled, with voxel PT for off-screen geometry.
#include "/lib/WaterSurface.glsl"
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

vec3 translucentReflection(vec3 V, vec3 geoN, vec3 N, vec3 F0, float roughness,
                           float traceWeight, vec3 ambient, ivec2 px, vec3 viewPos,
                           bool useOverrideFresnel, vec3 overrideFresnel) {
    vec3 envWeight = useOverrideFresnel ? overrideFresnel : evalEnvBRDF(F0, saturate(dot(N, V)), roughness);
    vec3 env = envWeight * ambient;
    #ifdef SPECULAR_REFLECTIONS
        if (traceWeight <= 0.0) return env;
        vec3 H;
        vec3 R = sampleReflectionDirection(V, N, roughness, px, frameCounter, H);
        float NdotL = dot(N, R);
        if (min(dot(geoN, R), NdotL) <= 1e-4) return env * (1.0 - traceWeight);
        vec3 screenColor = vec3(0.0);
        float screenWeight = 0.0;
        #ifdef SPECULAR_SSR
            if (vMatId == 1 || roughness >= 0.25) {
                screenWeight = traceTranslucentSSR(viewPos + mat3(gbufferModelView) * geoN * 0.04,
                     mat3(gbufferModelView) * R, true, screenColor);
            }
        #endif
        vec3 radiance = screenColor;
        if (screenWeight < 1.0) {
            float hitDist;
            uint entityPose;
            vec3 origin = makeCornerSafeRayOrigin(vWorldPos, geoN, V, length(viewPos));
            // A grazing ray can traverse a whole row of occupied water cells without hitting land.
            int smoothSteps = vMatId == 1 ? 2 * VOXEL_RES_XZ + VOXEL_RES_Y : SPECULAR_MAX_STEPS;
            vec3 skyThroughput;
            vec3 voxelColor = traceVoxelReflection(origin, R, roughness, px, smoothSteps, hitDist, entityPose, skyThroughput);
            if (maxOf(skyThroughput) > 0.0) {
                #ifdef LUMITHOS_END
                    vec3 glassSky = evalSky(R, true);
                #else
                    vec3 glassSky = usesMirrorDirection(roughness) ? waterReflectionSky(R) : evalSky(R, false);
                #endif
                voxelColor += skyThroughput * (vMatId == 1 ? waterReflectionSky(R) : glassSky);
            }
            radiance = mix(voxelColor, screenColor, screenWeight);
        }
        vec3 weight = useOverrideFresnel ? overrideFresnel : fresnelSchlick(F0, saturate(dot(V, H)));
        if (roughness >= 0.08) {
            weight *= smithGGX_G2OverG1(max(dot(N, V), 1e-4), NdotL, max(roughness * roughness, 0.002));
        }
        return mix(env, clamp(radiance, vec3(0.0), vec3(roughness < 0.12 ? 32.0 : 12.0)) * weight, traceWeight);
    #else
        return env;
    #endif
}

void main() {
    float waveDetail;
    vec3 waveSurface = waterSamplePosition(vWorldPos, waveDetail);
    if (renderScaleFactor < 1.0 && any(greaterThanEqual(ivec2(gl_FragCoord.xy), renderRes()))) discard;
    // Keep the atlas footprint for visible fragments at coverage and depth edges.
    vec2 uvDx = dFdx(vTexCoord);
    vec2 uvDy = dFdy(vTexCoord);
    ivec2 fragPx = ivec2(gl_FragCoord.xy);
    float opaqueDepth = texelFetch(depthtex1, fragPx, 0).r;
    #ifndef TRANSLUCENT_ENTITY
        // depthtex1 is the opaque depth captured before translucent terrain starts.
        if (gl_FragCoord.z > opaqueDepth) discard;
    #endif
    bool isWater = (vMatId == 1);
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
    bool viewFromInside = isWater && (isEyeInWater == 1);
    float f0Raw = isWater ? 0.02 : 0.04;
    #ifdef TRANSLUCENT_ENTITY
        float roughness = 0.92;
    #else
        float roughness = isWater ? 0.018 : ((vMatId == 2 && tex.a > 0.55 && tex.a < 0.9) ? 0.08 : 0.02);
    #endif
    vec3 albedo = srgbToLinear(tex.rgb);
    float pbrEmission = 0.0;
    float sss = 0.0;
    vec3 N;
    float ao = 1.0;

    if (isWater) {
        N = waterSurfaceNormal(waveSurface, geoN, V, waveDetail);
    } else {
        vec4 normTex = textureGrad(normals, vTexCoord, uvDx, uvDy);
        N = applyLabPBRNormal(geoN, vTangent, normTex.rg);
        ao = normTex.b > 0.01 ? normTex.b : 1.0;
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
            // Water and mirror-smooth glass already reflect the real sky disc via waterReflectionSky.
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

    float skyFactor = smoothstep(0.35, 0.95, vSkyLight);
    vec3 rcUp = queryRadianceCache(vWorldPos + geoN * 0.3, geoN, 0u, false);
    vec3 skyDirAmb = evalSky(geoN, false) * (0.15 + 0.85 * vSkyLight);
    vec3 ambient = (luma(rcUp) > 1e-5) ? mix(rcUp, max(rcUp, skyDirAmb), skyFactor) : skyDirAmb;

    float traceWeight = metal ? 1.0 : 1.0 - smoothstep(0.50, SPECULAR_ROUGH_CUTOFF, roughness);
    vec3 reflected = vec3(0.0);
    if (!viewFromInside)
        reflected = translucentReflection(V, geoN, N, F0, roughness, traceWeight, ambient, fragPx, viewPos,
                                          isWater, surfaceFresnel);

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
            L = transmittedFraction * L + reflected + sunSpec;
            T *= transmittedFraction;
        } else {
            L = waterLookingOut(vWorldPos, viewPos, -V, N, geoN, true, fragPx);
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
        L = L * apTrans + apInscatter * (1.0 - T);
    }
    if (any(isnan(L)) || any(isinf(L))) L = vec3(0.0);

    radianceOut = vec4(L, saturate(1.0 - luma(T)));
    // Multiplication preserves the water claim through glass, rain and particles.
    // At resolve this pixel can then choose just one representation of the fluid.
    transmitOut = vec4(T, isWater ? 0.0 : 1.0);
    #ifndef TRANSLUCENT_ENTITY
        // Split depth so a half-float target can still distinguish distant surfaces.
        float scaledDepth = max(gl_FragCoord.z, 1e-7) * 2048.0;
        float depthHigh = round(scaledDepth);
        layerDepthOut = vec2(depthHigh, scaledDepth - depthHigh);
    #endif
}
#endif
