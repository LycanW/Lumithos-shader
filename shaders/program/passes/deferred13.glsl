
// Pass: Combine Direct Sunlight + Emission + Diffuse GI + Specular GI + Sky + Debug Views,
// and publish prevGuideImg and local surface lighting for screen-space hits.
#define LUMI_TRACE_VISIBILITY
#include "/program/IrisBindings.glsl"
#include "/lib/history/GuideLayout.glsl"
#include "/lib/frame/Projection.glsl"
#include "/lib/surface/EyeLightmap.glsl"
#include "/lib/lighting/RasterWeights.glsl"
#include "/lib/surface/GBuffer.glsl"
#include "/lib/surface/LabPBR.glsl"
#include "/lib/surface/SpecularResponse.glsl"
#include "/lib/environment/SkyShadow.glsl"
#include "/lib/environment/Clouds.glsl"
#include "/lib/cache/RadianceCache.glsl"
#include "/lib/sampling/LightSampling.glsl"
#include "/lib/history/SurfaceGuide.glsl"
#include "/lib/translucency/Water.glsl"
#include "/lib/translucency/WaterBeamField.glsl"
#include "/lib/lighting/RasterLighting.glsl"
#include "/lib/compat/DistantBlockLight.glsl"

layout(local_size_x = 8, local_size_y = 8) in;

layout(rgba16f) uniform writeonly image2D colorimg0;
layout(rgba16f) uniform writeonly image2D colorimg5;
layout(rgba32f) uniform writeonly image2D prevGuideImg;

#ifdef LOD_MOD_ACTIVE
layout(rgba16f) uniform writeonly image2D colorimg3;
layout(rgba16f) uniform writeonly image2D colorimg4;

// After lighting, these same pixels can store LOD water. Mirrors still need 4.a.
void prepareDistantWater(ivec2 px, float specularDistance) {
    imageStore(colorimg3, px, vec4(0.0));
    imageStore(colorimg4, px, vec4(1.0, 1.0, 1.0, specularDistance));
}
#endif

uniform ivec2 eyeBrightness;

vec3 evalHeldLightColor(int itemId) {
    if (itemId == 20001) return vec3(0.38, 0.94, 1.00); // Soul fire
    if (itemId == 20002) return vec3(0.74, 0.95, 1.00); // Sea lantern / beacon
    if (itemId == 20003) return vec3(1.00, 0.24, 0.20); // Redstone
    if (itemId == 20004) return vec3(1.00, 0.91, 0.78); // End rod / glowstone
    if (itemId == 20005) return vec3(0.78, 0.40, 1.00); // Amethyst / arcane
    if (itemId == 20006) return vec3(0.52, 1.00, 0.60); // Verdant froglight
    return vec3(1.00, 0.55, 0.11);                      // Torch / lantern / lava default (matches placed flame!)
}

// Both contact shadows interpolate clip XY and linear eye depth along a clipped ray.
struct ContactRay {
    vec3 start;
    vec3 delta;
    float distanceToEnd;
};

const float CONTACT_NEAR = 0.15;

float contactPixelSize(float viewZ, out vec2 projScale) {
    projScale = vec2(gbufferProjection[0][0], gbufferProjection[1][1]);
    vec2 invRes = texelSize();
    return 2.0 * viewZ * max(invRes.x / max(abs(projScale.x), 1e-4), invRes.y / max(abs(projScale.y), 1e-4));
}

vec3 contactClip(vec3 view, vec2 projScale) {
    return vec3(projScale * view.xy + gbufferProjection[2].xy * view.z, -view.z);
}

bool projectContactRay(vec3 startView, vec3 endView, vec2 projScale, out ContactRay ray) {
    if (-endView.z < CONTACT_NEAR) {
        float tClamp = saturate((startView.z + CONTACT_NEAR) / min(startView.z - endView.z, -1e-4));
        endView = mix(startView, endView, tClamp);
    }
    ray.distanceToEnd = length(endView - startView);
    if (ray.distanceToEnd <= 1e-3) return false;
    ray.start = contactClip(startView, projScale);
    ray.delta = contactClip(endView, projScale) - ray.start;
    return true;
}

bool contactShadowPixel(ContactRay ray, float t, vec2 res, out vec3 sampleClip, out ivec2 q) {
    sampleClip = ray.start + ray.delta * t;
    if (sampleClip.z <= CONTACT_NEAR) return false;
    vec2 uv = (sampleClip.xy / sampleClip.z) * 0.5 + 0.5;
    #ifdef TAA_ENABLED
        uv += currentTaaJitterNdc() * 0.5;
    #endif
    if (any(lessThan(uv, vec2(0.001))) || any(greaterThanEqual(uv, vec2(0.999)))) return false;
    q = ivec2(uv * res);
    return true;
}

bool nativeContactDepth(ivec2 q, out float viewZ) {
    float depth = texelFetch(depthtex1, q, 0).r;
    if (depth >= 0.999999) return false;
    viewZ = linearizeDepth(depth);
    return true;
}

bool accumulateContactOcclusion(float depthDiff, float penumbra, float thickness, inout float maxOcc) {
    float frontOcc = smoothstep(0.0, penumbra, depthDiff);
    float backFade = 1.0 - smoothstep(thickness * 0.55, thickness, depthDiff);
    maxOcc = max(maxOcc, frontOcc * backFade);
    return maxOcc > 0.99;
}

// Perspective-exact clip-space depth contact shadow for held-item dynamic lights:
// - Interpolates homogeneous clip coordinates (sampleClip.z == exact linear view depth) to avoid
//   non-linear NDC depth self-intersection on front-facing close surfaces.
// - Uses pixel-world-size grazing bias, near-plane ray clamping, cubic contact-concentrated steps,
//   and smooth front-penumbra / back-thickness occlusion (ignoring the hand holding the light).
float traceHeldLightShadow(vec3 viewPos, vec3 viewGeoN, vec3 lightViewPos, vec3 viewLightDir, bool isOriginHand, float noise) {
    float viewZ = -viewPos.z;
    vec2 projScale;
    float pixelWorldSize = contactPixelSize(viewZ, projScale);
    float geoNdotL = saturate(dot(viewGeoN, viewLightDir));

    vec3 startView = viewPos
        + viewGeoN * min(pixelWorldSize * (0.9 + 1.0 / max(geoNdotL, 0.15)), 0.08)
        + viewLightDir * min(pixelWorldSize * 1.0, 0.04);

    ContactRay ray;
    if (!projectContactRay(startView, lightViewPos, projScale, ray)) return 1.0;

    const int STEPS = 16;
    const float invSamples = 1.0 / float(STEPS);
    vec2 res = screenSize();
    float maxOcc = 0.0;

    for (int i = 0; i < STEPS; ++i) {
        float u = (float(i) + noise) * invSamples;
        float t = u * (0.10 + u * (0.30 + 0.60 * u));

        vec3 sampleClip;
        ivec2 q;
        if (!contactShadowPixel(ray, t, res, sampleClip, q)) break;
        float sampleViewZ;
        if (!nativeContactDepth(q, sampleViewZ)) continue;
        float depthDiff = sampleClip.z - sampleViewZ;
        if (depthDiff > 0.0) {
            uint w1 = texelFetch(colortex1, q, 0).g;
            bool isHandSample = gBufferIsHand(w1);
            // Ignore the hand holding this light source while keeping the opposite hand as a caster.
            if (isHandSample && sampleClip.x * lightViewPos.x > 0.0) continue;

            float travelDist = ray.distanceToEnd * t;
            float stepZ = abs(ray.delta.z) * (0.10 + u * (0.60 + 1.80 * u)) * invSamples;
            float penumbra;
            float thickness;
            if (isOriginHand) {
                penumbra  = max(pixelWorldSize * 2.0, 0.006 + travelDist * 0.05);
                thickness = clamp(0.10 + travelDist * 0.50 + stepZ * 1.5, 0.10, 0.55);
            } else if (isHandSample) {
                penumbra  = max(pixelWorldSize * 2.0, 0.015 + travelDist * 0.06);
                thickness = clamp(0.20 + travelDist * 0.50 + stepZ * 1.5, 0.20, 0.80);
            } else {
                penumbra  = max(pixelWorldSize * 2.5, 0.008 + travelDist * 0.07);
                thickness = clamp(0.15 + travelDist * 0.65 + stepZ * 2.2, 0.15, 2.40);
            }

            if (accumulateContactOcclusion(depthDiff, penumbra, thickness, maxOcc)) break;
        }
    }

    return 1.0 - 0.82 * maxOcc;
}

void evalHeldHandLight(int lightVal, int itemId, int hand, GBufferMat mat, vec3 viewPos, vec3 viewDir,
                       vec3 F0_rgb, bool isMetal, vec3 viewGeoN, float dither,
                       inout vec3 outDiffuse) {
    if (lightVal <= 0) return;

    vec3 handViewPos = vec3(hand == 0 ? 0.45 : -0.45, 0.0, 0.0);
    bool fromModel = false;
    #ifdef ENTITY_REFLECTIONS_ENABLED
        if (itemId == HELD_TORCH_ID) {
            ivec4 moment = entityPool.heldLightMoments[hand];
            fromModel = moment.w > 0;
            if (fromModel) handViewPos = vec3(moment.xyz) / float(moment.w);
        }
    #endif
    bool isSameHand = mat.isHand && (viewPos.x * handViewPos.x > 0.0);
    vec3 effectiveLightPos;
    if (isSameHand) {
        effectiveLightPos = vec3(0.0);
    } else if (mat.isHand || fromModel) {
        effectiveLightPos = handViewPos;
    } else {
        effectiveLightPos = handViewPos * smoothstep(0.05, 0.35, -viewPos.z);
    }

    vec3 toLightView = effectiveLightPos - viewPos;
    float dist = length(toLightView);
    float maxRange = 4.0 + float(lightVal) * 0.95;
    if (dist >= maxRange) return;

    vec3 viewLightDir = toLightView / max(dist, 1e-4);
    vec3 L = normalize(mat3(gbufferModelViewInverse) * viewLightDir);
    float NdotL = max(dot(mat.shadeNormal, L), 0.0);
    float geoHorizon = smoothstep(0.0, 0.08, dot(mat.geoNormal, L));
    float backNL = (mat.isFoliage && !mat.isHand) ? max(dot(-mat.geoNormal, L), 0.0) : 0.0;
    if ((NdotL <= 0.0 || geoHorizon <= 0.0) && backNL <= 0.0) return;

    float rNorm = dist / maxRange;
    float r2 = rNorm * rNorm;
    float window = saturate(1.0 - r2 * r2);
    float atten = (window * window) / (dist * dist + 0.35);
    float power = (float(lightVal) / 15.0) * 5.2;
    vec3 lightRad = evalHeldLightColor(itemId) * (power * atten);

    float vis = 0.0;
    if (NdotL > 0.0 && geoHorizon > 0.0) {
        float shadow = 1.0;
        if (!isSameHand) {
            shadow = traceHeldLightShadow(viewPos, viewGeoN, effectiveLightPos, viewLightDir, mat.isHand, dither);
            float shadowDistFade = 1.0 - smoothstep(maxRange * 0.65, maxRange, dist);
            shadow = mix(1.0, shadow, shadowDistFade);
        }
        vis = shadow * geoHorizon;
    }

    if (vis > 1e-4) {
        vec3 H = normalize(L + viewDir);
        vec3 F = fresnelSchlick(F0_rgb, saturate(dot(viewDir, H)));
        vec3 kD = isMetal ? vec3(0.0) : (1.0 - F);
        // Reflections only show real geometry (such as captured entity torch models), never a virtual point disc.
        outDiffuse += mat.albedo * INV_PI * kD * lightRad * (NdotL * vis);
    }

    if (backNL > 0.0) {
        outDiffuse += mat.albedo * mat.albedo * INV_PI * lightRad * (mat.sss * backNL * 0.45);
    }
}

// Perspective-exact clip-space Screen-Space Sun Shadow (Contact + Distant Auto-Extension):
// - Inside shadowDistance (shadowCoverage ~ 1): tight contact shadow plugs thin-geometry bias leaks.
// - Beyond shadowDistance (shadowCoverage -> 0): ray length automatically extends to 12..80 blocks so
//   distant mountains, builds, and forests cast continuous directional sun shadows with zero range ring!
float traceSunScreenSpaceShadow(vec3 viewPos, vec3 viewGeoN, vec3 viewLightDir, float shadowCoverage, bool isOriginHand, bool isFoliage, float noise) {
    if (isOriginHand) return 1.0;

    float viewZ = -viewPos.z;
    vec2 projScale;
    float pixelWorldSize = contactPixelSize(viewZ, projScale);
    float geoNdotL = saturate(dot(viewGeoN, viewLightDir));

    float nearLen = isFoliage ? clamp(0.22 + sqrt(viewZ) * 0.06, 0.22, 0.85) : clamp(0.16 + sqrt(viewZ) * 0.07, 0.16, 1.10);
    float farLen  = clamp(viewZ * 0.35, 12.0, 84.0);
    float rayLen  = mix(farLen, nearLen, shadowCoverage);

    vec3 startView = viewPos
        + viewGeoN * min(pixelWorldSize * (1.2 + 1.2 / max(geoNdotL, 0.15)), 0.14 + 0.0035 * viewZ)
        + viewLightDir * min(pixelWorldSize * 1.2, 0.08 + 0.002 * viewZ);

    ContactRay ray;
    if (!projectContactRay(startView, startView + viewLightDir * rayLen, projScale, ray)) return 1.0;

    const int STEPS = 10;
    const float invSamples = 1.0 / float(STEPS);
    vec2 res = screenSize();
    float maxOcc = 0.0;

    for (int i = 0; i < STEPS; ++i) {
        float u = (float(i) + noise) * invSamples;
        float t = u * (0.12 + u * (0.33 + 0.55 * u));

        vec3 sampleClip;
        ivec2 q;
        if (!contactShadowPixel(ray, t, res, sampleClip, q)) break;
        float sampleViewZ;
        #ifdef LOD_MOD_ACTIVE
            vec3 sampledView;
            if (!opaqueSceneView(q, sampledView)) continue;
            sampleViewZ = -sampledView.z;
        #else
            if (!nativeContactDepth(q, sampleViewZ)) continue;
        #endif
        float depthDiff = sampleClip.z - sampleViewZ;
        if (depthDiff > 0.0) {
            if (sampleViewZ < 2.5) {
                uint w1 = texelFetch(colortex1, q, 0).g;
                if (gBufferIsHand(w1)) continue; // never let first-person hand shadow the world
            }

            float travelDist = ray.distanceToEnd * t;
            float stepZ = abs(ray.delta.z) * (0.12 + u * (0.66 + 1.65 * u)) * invSamples;
            float penumbra  = max(pixelWorldSize * 2.2, 0.010 + travelDist * 0.055);
            float maxThick  = mix(max(3.5, viewZ * 0.12), 1.2, shadowCoverage);
            float thickness = clamp(0.14 + travelDist * 0.45 + stepZ * 2.0, 0.14, maxThick);

            if (accumulateContactOcclusion(depthDiff, penumbra, thickness, maxOcc)) break;
        }
    }

    float occStrength = isFoliage ? 0.80 : 1.0;
    return 1.0 - occStrength * maxOcc;
}

// Incident radiance for surfaces without a traced reflection. Use the local
// irradiance for blocked directions and broad lobes. Only the hand can use the
// eye probe. The analytic GGX term already accounts for the sun and moon.
vec3 untracedSpecular(vec3 direction, float roughness, vec3 local, float skyLight,
                      float horizonVisibility, bool hand) {
    #ifdef LUMITHOS_END
        float skyVisibility = horizonVisibility;
    #elif defined(LUMITHOS_NETHER)
        float skyVisibility = 0.0;
    #else
        float skyVisibility = reflectionSkyVisibility(skyLight) * horizonVisibility
                            * smoothstep(-0.15, 0.20, direction.y);
    #endif
    #ifdef DIFFUSE_PATH_TRACING
        if (hand) {
            local = diffuseSkyForNormal(direction, IRRADIANCE_HAND);
            skyVisibility = skyVisForNormal(direction);
        }
    #endif
    float skyWeight = skyVisibility * (1.0 - roughness * roughness);
    if (skyWeight <= 0.0) return local;
    #ifdef LUMITHOS_END
        vec3 sky = detailedSky(direction);
    #else
        vec3 sky = diffuseSky(direction);
    #endif
    return mix(local, sky, skyWeight);
}

void main() {
    ivec2 px = ivec2(gl_GlobalInvocationID.xy);
    ivec2 res = ivec2(screenSize());
    if (any(greaterThanEqual(px, res))) return;

    // Luminolith DrainGrid + scanPrimaryGrid: promote lookup-queued cells and
    // queue primary visible cells as build jobs for the next prepare4.
    lumScanPrimaryGridPixel(px);
    {
        uint linear = uint(px.y) * uint(res.x) + uint(px.x);
        if (linear < LUM_MAX_PENDING_KEYS) lumDrainPendingGrid(linear);
    }

    vec2 uv = (vec2(px) + 0.5) * texelSize();
    float depth = texelFetch(depthtex1, px, 0).r;
    vec3 viewPos;
    bool distant = false;
    #ifdef LOD_MOD_ACTIVE
        if (depth >= 0.999999) distant = distantViewAt(LOD_DEPTH_DEFERRED_OPAQUE, px, viewPos);
    #endif
    if (depth >= 0.999999 && !distant) {
        vec3 skyDir = screenSkyDirection(uv);
        #if defined(VOLUMETRIC_CLOUDS) && DEBUG_VIEW == 0
            // The active cloud renderer composites against the primary depth.
            vec3 sky = evalSkyAtmosphere(skyDir, true);
        #else
            float angularFootprint = max(2.0 / (abs(gbufferProjection[0][0]) * float(res.x)),
                                         2.0 / (abs(gbufferProjection[1][1]) * float(res.y)));
            vec3 sky = evalVisibleSky(skyDir, angularFootprint);
        #endif
        imageStore(colorimg0, px, vec4(sky, 1.0));
        imageStore(colorimg5, px, vec4(sky, 1.0));
        imageStore(prevGuideImg, px + prevGuideOffset(frameCounter), skyHistoryGuide());
        #ifdef LOD_MOD_ACTIVE
            prepareDistantWater(px, 0.0);
        #endif
        return;
    }

    GBufferMat mat = readGBuffer(px);
    vec2 handLightmap = vec2(0.0);
    if (mat.isHand) {
        handLightmap = handLightmapAtEye(eyeBrightness);
    }
    // gbuffers_hand does NOT apply TAA jitter, so never subtract taaJitter when unprojecting hand pixels!
    if (mat.isHand) {
        vec4 vp = gbufferProjectionInverse * vec4(vec3(uv, depth) * 2.0 - 1.0, 1.0);
        viewPos = vp.xyz / vp.w;
    } else if (!distant) {
        viewPos = screenToView(vec3(uv, depth));
    }
    vec3 worldPos = viewToWorld(viewPos);
    #if defined(LOD_MOD_ACTIVE) && defined(TERRAIN_FOG)
        if (distant && ((px.x | px.y) & 3) == 0 && !mat.isFoliage && mat.geoNormal.y > 0.75 && mat.skyLight > 0.45)
            captureFogGround(worldPos, true);
    #endif
    vec3 viewDir  = normalize(mat3(gbufferModelViewInverse) * (-viewPos));
    vec2 rasterWeights = mat.isHand ? vec2(0.0) : rasterDiffuseWeights(worldPos);
    if (distant) rasterWeights = vec2(1.0);
    vec2 jitterNdc = currentTaaJitterNdc();
    // Use the terrain mesh's lightmap so the same face keeps its lighting when
    // its neighbours leave the screen or disappear behind foreground geometry.
    vec2 lightmap = vec2(mat.blockLight, mat.skyLight);
    #ifdef DISTANT_HORIZONS
        if (distant) lightmap.x = distantBlockLightAt(worldPos, mat.geoNormal, lightmap.x);
    #endif
    float skyLight = mat.isHand ? handLightmap.y : lightmap.y;
    vec3 diffuseNormal = mat.shadeNormal;
    bool tracedSpecular = !distant && hasSpecularTrace(mat.roughness, mat.f0, mat.isHand);

    imageStore(prevGuideImg, px + prevGuideOffset(frameCounter), surfaceHistoryGuide(mat, viewPos));

    // Direct Sunlight / Moonlight:
    // - Inside shadowDistance: Contact-Hardening Blue-Noise PCSS + tight screen-space contact shadow.
    // - Transition & beyond shadowDistance: smooth spherical handoff into distant screen-space sun
    //   shadows * skyLight occlusion (eliminates visible shadow range circle all the way to horizon!).
    vec3 lightDir = getShadowLightDir();
    vec3 directCol = getDirectLightColor();
    float NdotL = max(dot(mat.shadeNormal, lightDir), 0.0);
    float geoHorizon = smoothstep(0.0, 0.08, dot(mat.geoNormal, lightDir));
    vec3 shadowVis = vec3(0.0);
    #ifdef LUMITHOS_END
        // Flash visibility comes from the shadow tests, not the daylight lightmap.
        const bool receivesDirect = true;
        const float distantSky = 1.0;
    #else
        bool receivesDirect = !mat.isHand || skyLight > 0.0;
        float distantSky = smoothstep(0.42, 0.94, skyLight);
    #endif
    if (receivesDirect && NdotL > 0.0 && geoHorizon > 0.0 && maxOf(directCol) > 1e-4) {
        vec2 shNoise = stbn2D(px, mat.isHand ? 0 : frameCounter, 7u);
        float shadowCoverage = 0.0;
        float waterPath = 0.0;
        vec3 smVis = sampleShadowPCSS(worldPos, mat.geoNormal, shNoise.x, shadowCoverage, waterPath);

        float ssSun = 1.0;
        if (!mat.isHand && (shadowCoverage < 0.99 || maxOf(smVis) > 0.01)) {
            vec3 viewGeoN = normalize(mat3(gbufferModelView) * mat.geoNormal);
            vec3 viewLightDir = normalize(mat3(gbufferModelView) * lightDir);
            // The shadow map contains vanilla casters only. A LOD receiver
            // inside its footprint still needs the longer terrain-depth trace.
            ssSun = traceSunScreenSpaceShadow(viewPos, viewGeoN, viewLightDir, distant ? 0.0 : shadowCoverage, mat.isHand, mat.isFoliage, shNoise.y);
        }

        vec3 distantVis = vec3(distantSky * ssSun);
        vec3 nearVis    = smVis * ssSun * (distant ? distantSky : 1.0);
        shadowVis = mix(distantVis, nearVis, shadowCoverage) * geoHorizon;

        #if defined(VOLUMETRIC_CLOUDS) && defined(CLOUD_SHADOWS)
            if (maxOf(shadowVis) > 1e-4) {
                shadowVis *= evalCloudShadow(mat.isHand ? vec3(0.0) : worldPos, lightDir);
            }
        #endif

        // A near receiver intersects the same focused beam that lit the water
        // immediately above it. Retain the procedural projection farther out.
        if (waterPath > 0.02 && maxOf(shadowVis) > 1e-4) {
            vec3 causticPos = mat.isHand ? vec3(0.0) : worldPos;
            float fieldWeight = 0.0, gain = 1.0;
            #if defined(WATER_CAUSTICS) && defined(LUMITHOS_OVERWORLD)
                vec3 sunInWater = -refract(-lightDir, vec3(0, 1, 0), 1.0 / WATER_IOR);
                gain = waterBeamGain(causticPos, sunInWater, waterPath * max(lightDir.y, 0.0), fieldWeight);
            #endif
            if (fieldWeight < 1.0) {
                float distantGain = evalWaterCaustics(waterWorldPosition(causticPos), lightDir, waterPath).r;
                gain = mix(distantGain, gain, fieldWeight);
            }
            shadowVis *= mix(1.0, gain, shadowCoverage);
        }
    }
    vec3 directDiffuse = mat.albedo * INV_PI * directCol * (NdotL * shadowVis);

    // Physical LabPBR 1.3 subsurface scattering via Beer-Lambert shadow-map optical thickness:
    // - Thin foliage/plants (leaves, grass, vines) transmit lush dappled backlight through canopies.
    // - Solid mineral/wax/ice SSS (quartz, marble, snow, candles) stays strictly airtight through
    //   1-block-thick walls (zero corridor light leaks & zero grazing stripes!) while glowing softly at thin edges.
    vec3 sssLight = vec3(0.0);
    if (mat.sss > 0.0 && !mat.isHand && maxOf(directCol) > 1e-4 && dot(mat.geoNormal, lightDir) < 0.0) {
        sssLight = evalMaterialSubsurface(worldPos, mat.geoNormal, lightDir, viewDir, directCol, mat.albedo,
                                          mat.sss, mat.isFoliage, stbn2D(px, frameCounter, 8u).x);
    }

    // Direct Specular Highlight (Cook-Torrance GGX with Height-Correlated Smith Visibility & LabPBR RGB F0)
    // Match deferred2.csh's grazing normal-map horizon fix so steep bevels keep consistent NdotV/Fresnel!
    mat.shadeNormal = fixGrazingShadeNormal(mat.shadeNormal, mat.geoNormal, viewDir);
    vec3 F0_rgb = evalLabPBRF0(mat.f0, mat.albedo);
    bool isMetal = isLabPBRMetal(mat.f0);
    float NdotV = max(dot(mat.shadeNormal, viewDir), 1e-4);
    vec3 directSpec = vec3(0.0);
    vec3 kD_direct = isMetal ? vec3(0.0) : (1.0 - evalEnvBRDF(F0_rgb, NdotV, mat.roughness));
    #ifdef LUMITHOS_OVERWORLD
        // Only Overworld has a visible solar/lunar disc in the sky. Smooth mirrors with
        // traced reflections already reflect that real disc via evalMirrorSky, so skip
        // the analytic lobe on them to avoid double-drawing.
        bool mirrorReflectsSkyDisc = tracedSpecular && usesMirrorDirection(mat.roughness);
        if (NdotL > 0.0 && maxOf(shadowVis) > 0.0) {
            vec3 H = normalize(lightDir + viewDir);
            float VdotH = saturate(dot(viewDir, H));
            vec3 F = fresnelSchlick(F0_rgb, VdotH);
            if (!mirrorReflectsSkyDisc) {
                float NdotH = max(dot(mat.shadeNormal, H), 0.0);
                directSpec = F * directGGXLobe(NdotV, NdotL, NdotH, mat.roughness) * directCol * (NdotL * shadowVis);
            }
            if (!isMetal) kD_direct = 1.0 - F;
        }
    #endif

    vec3 diffuseGI;
    float horizonVisibility = 1.0;
    if (mat.isHand) {
        #ifdef DIFFUSE_PATH_TRACING
            diffuseGI = diffuseSkyForNormal(mat.shadeNormal, IRRADIANCE_HAND);
        #else
            diffuseGI = rasterBlockLighting(handLightmap.x) + rasterSkyLighting(diffuseNormal, handLightmap.y);
        #endif
    } else {
        diffuseGI = vec3(0.0);
        if (rasterWeights.y < 1.0)
            diffuseGI = (1.0 - rasterWeights.y) * max(texelFetch(colortex3, px, 0).rgb, vec3(0.0));
        if (rasterWeights.x > 0.0) {
            vec3 bentNormal;
            horizonVisibility = rasterGTAO(px, res, viewPos, mat.geoNormal, jitterNdc, bentNormal);
            // Rotate normal-map detail with the bent geometric normal.
            vec3 tiltAxis = cross(mat.geoNormal, bentNormal);
            vec3 tilt = cross(tiltAxis, diffuseNormal);
            vec3 skyNormal = diffuseNormal + tilt + cross(tiltAxis, tilt) / (1.0 + dot(mat.geoNormal, bentNormal));
            vec3 aoBounce = gtaoMultiBounce(horizonVisibility, mat.albedo);
            diffuseGI += rasterWeights.x * aoBounce * rasterSkyLighting(skyNormal, lightmap.y);
            diffuseGI += rasterWeights.y * mix(vec3(1.0), aoBounce, 0.55) * rasterBlockLighting(lightmap.x);
            #ifdef DIFFUSE_PATH_TRACING
                // Fade in horizon occlusion with raster skylight at the voxel boundary.
                horizonVisibility = mix(1.0, horizonVisibility, rasterWeights.x);
            #endif
        }
    }
    // Select by trace eligibility, never by the colour of a valid dark hit.
    float specTraceFade = mat.isHand ? 1.0 : specularTraceWeight(mat.roughness, isMetal);
    vec3 specularGI = diffuseGI;
    float specularDistance = distant ? 0.0 : -1.0;
    if (tracedSpecular) {
        vec4 sampleGI = texelFetch(colortex4, px, 0);
        specularGI = max(sampleGI.rgb, vec3(0.0));
        specularDistance = sampleGI.a;
    } else if (specTraceFade > 0.0) {
        vec3 reflDir = clampReflectionAboveGeo(reflect(-viewDir, mat.shadeNormal), mat.geoNormal, viewDir);
        specularGI = untracedSpecular(reflDir, mat.roughness, diffuseGI, skyLight, horizonVisibility, mat.isHand);
    }
    #ifdef LOD_MOD_ACTIVE
        prepareDistantWater(px, specularDistance);
    #endif
    vec3 emissive   = (mat.emission > 0.0) ? (mat.albedo * (mat.emission * EMISSIVE_SCALE)) : vec3(0.0);

    // Apply the preintegrated BRDF strength to the filtered reflection lighting.
    // Metals use the traced signal at all roughnesses. Rough dielectrics blend toward diffuse GI.
    vec3 envBrdf = evalEnvBRDF(F0_rgb, NdotV, mat.roughness);
    vec3 kD_env  = isMetal ? vec3(0.0) : (1.0 - envBrdf);
    vec3 specEnv = mix(diffuseGI, specularGI, specTraceFade);

    // LabPBR material AO (normals.b) on indirect diffuse + Lagarde specular occlusion on indirect specular.
    float specOcc = saturate(pow(NdotV + mat.ao, exp2(-16.0 * mat.roughness - 1.0)) - 1.0 + mat.ao);

    // Handheld dynamic lighting (main hand + off-hand) with perspective-exact screen-space contact shadows.
    // Uniform early-out costs 0.00ms whenever neither hand holds an emissive item!
    vec3 heldDiffuse = vec3(0.0);
    if (heldBlockLightValue > 0 || heldBlockLightValue2 > 0) {
        vec3 viewGeoN = normalize(mat3(gbufferModelView) * mat.geoNormal);
        float heldDither = stbn2D(px, mat.isHand ? 0 : frameCounter, 14u).x;
        for (int hand = 0; hand < 2; ++hand) {
            int light = hand == 0 ? heldBlockLightValue : heldBlockLightValue2;
            int item = hand == 0 ? heldItemId : heldItemId2;
            float dither = hand == 0 ? heldDither : fract(heldDither + 0.5);
            evalHeldHandLight(light, item, hand, mat, viewPos, viewDir,
                              F0_rgb, isMetal, viewGeoN, dither, heldDiffuse);
        }
    }

    vec3 diffuseLit = directDiffuse * kD_direct + sssLight * kD_direct + heldDiffuse + (diffuseGI * mat.albedo) * (kD_env * mat.ao) + emissive;
    vec3 finalLit   = diffuseLit + directSpec + specEnv * envBrdf * specOcc;

    // A screen hit sees the metal from another direction. Store its local, angularly averaged response.
    vec3 localHit = diffuseLit;
    if (isMetal) {
        // 2/3 is the mean cosine over a cosine-weighted hemisphere.
        localHit += evalEnvBRDF(F0_rgb, 2.0 / 3.0, mat.roughness) * diffuseGI * mat.ao;
        localHit += evalEnvBRDF(F0_rgb, NdotL, mat.roughness) * (INV_PI * NdotL) * directCol * shadowVis;
    }
    imageStore(colorimg5, px, vec4(localHit, mat.emission));

    // Physical Aerial Perspective (distant Rayleigh+Mie haze & seamless horizon dissolve).
    if (!mat.isHand && isEyeInWater == 0) {
        vec3 apTrans, apInscatter;
        evalAerialPerspective(worldPos, -viewDir, mat.skyLight, apTrans, apInscatter);
        finalLit = finalLit * apTrans + apInscatter;
    }

    // Optional Debug Visualizations
    #if DEBUG_VIEW == 1 || DEBUG_VIEW == 2
        finalLit = diffuseGI;
    #elif DEBUG_VIEW == 3
        finalLit = specularGI;
    #elif DEBUG_VIEW == 4
        finalLit = mat.isHand ? diffuseGI : readRadianceCache(worldPos, mat.geoNormal);
    #elif DEBUG_VIEW == 5
        ivec3 vCoord = worldToVoxelCell(worldPos - mat.geoNormal * 0.05);
        vec3 dbg = vec3(0.05, 0.05, 0.15);
        if (inVoxelBounds(vCoord)) {
            if (cellHasTerrain(texelFetch(voxelGridTex, vCoord, 0).r)) {
                SurfaceVoxel sv = readSurface(voxelLinearIndex(vCoord));
                bool hasT1 = (sv.face[0] | sv.face[1] | sv.face[2] | sv.face[3] | sv.face[4] | sv.face[5]) != 0u;
                bool hasT2 = (sv.primHead != PRIM_END);
                dbg = vec3(hasT2 ? 1.0 : 0.0, hasT1 ? 1.0 : 0.0, 0.0);
            }
        }
        finalLit = dbg;
    #elif DEBUG_VIEW == 6
        finalLit = saturate(vec3(
            luma(directDiffuse * kD_direct + directSpec) * 2.5,
            luma(specEnv * envBrdf * specOcc) * 4.0,
            luma((diffuseGI * mat.albedo) * (kD_env * mat.ao) + sssLight * kD_direct) * 2.5
        ));
    #endif

    // Preserve analytic highlight peaks through lighting and keep the RGBA16F store finite.
    imageStore(colorimg0, px, vec4(min(finalLit, vec3(65504.0)), 1.0));
}
