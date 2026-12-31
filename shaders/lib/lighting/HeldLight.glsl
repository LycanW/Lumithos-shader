#ifndef LUMI_HELD_LIGHT_GLSL
#define LUMI_HELD_LIGHT_GLSL

#include "/lib/surface/GGX.glsl"
#include "/lib/lighting/ContactShadows.glsl"
#include "/lib/surface/GBuffer.glsl"
#include "/lib/scene/HeldLightMoments.glsl"

vec3 evalHeldLightColor(int itemId) {
    if (itemId == 20001) return vec3(0.38, 0.94, 1.00); // Soul fire
    if (itemId == 20002) return vec3(0.74, 0.95, 1.00); // Sea lantern / beacon
    if (itemId == 20003) return vec3(1.00, 0.24, 0.20); // Redstone
    if (itemId == 20004) return vec3(1.00, 0.91, 0.78); // End rod / glowstone
    if (itemId == 20005) return vec3(0.78, 0.40, 1.00); // Amethyst / arcane
    if (itemId == 20006) return vec3(0.52, 1.00, 0.60); // Verdant froglight
    return vec3(1.00, 0.55, 0.11);                      // Torch / lantern / lava default (matches placed flame!)
}

void evalHeldHandLight(int lightVal, int itemId, int hand, GBufferMat mat, vec3 viewPos, vec3 viewDir,
                       vec3 F0_rgb, bool isMetal, vec3 viewGeoN, float dither,
                       inout vec3 outDiffuse) {
    if (lightVal <= 0) return;

    vec3 handViewPos = vec3(hand == 0 ? 0.45 : -0.45, 0.0, 0.0);
    bool fromModel = false;
    #ifdef ENTITY_REFLECTIONS_ENABLED
        if (itemId == HELD_TORCH_ID) {
            fromModel = readHeldLightPosition(hand, handViewPos);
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

#endif
