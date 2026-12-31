#ifndef LUMI_AIR_PATH_GLSL
#define LUMI_AIR_PATH_GLSL

#include "/lib/surface/Transmission.glsl"
#include "/lib/sampling/BlueNoise.glsl"
#include "/lib/surface/Lightmap.glsl"
#include "/lib/frame/ShadowProjection.glsl"

#include "/lib/scene/TerrainGrid.glsl"

#if defined(LUMITHOS_OVERWORLD) && (defined(AERIAL_PERSPECTIVE) || defined(TERRAIN_FOG))
#define LUMI_AIR_PATH
#include "/lib/environment/SkyShadow.glsl"
#include "/lib/lighting/RasterLighting.glsl"

// Air transport from camera to one surface. Each layer on this pixel
// integrates a prefix of the same ray, with identical jitter and visibility.
struct AirPath {
    vec3 T;
    vec3 L;
};

struct AirSource {
    vec3 extinction;
    vec3 direct;
    vec3 ambient;
};

vec3 airExtinction() {
    #ifdef AERIAL_PERSPECTIVE
        return lumiFrame.airExtinction.rgb;
    #else
        return vec3(0.0);
    #endif
}

AirSource airSource(vec3 dir, vec3 lightDir, float skyAccess) {
    #ifdef AERIAL_PERSPECTIVE
        vec2 phase = atmoLightPhase(dir, lightDir);
        vec3 lobe = lumiFrame.airRayleigh.rgb * phase.x + lumiFrame.airMie.rgb * phase.y;
        return AirSource(airExtinction(), lobe * getDirectLightColor(), lumiFrame.airAmbient.rgb * skyAccess);
    #else
        return AirSource(vec3(0.0), vec3(0.0), vec3(0.0));
    #endif
}

#ifdef LUMI_FOG_TERRAIN_GRID
const float airNearLimit = max(shadowDistance, fogRange);
#else
const float airNearLimit = shadowDistance;
#endif

// D13 has selected the opaque surface, including distant terrain. Keep
// that same ray grid for weather, water and every layer of glass.
#ifdef LOD_MOD_ACTIVE
#include "/lib/history/CurrentDepth.glsl"
#endif
float airSpan(ivec2 px, float viewCos) {
    #ifdef LOD_MOD_ACTIVE
        float z = currentOpaqueDepth(px);
        return z > 0.0 ? min(airNearLimit, z / viewCos) : airNearLimit;
    #else
        float depth = texelFetch(depthtex1, px, 0).r;
        return depth < 0.999999 ? min(airNearLimit, linearizeDepth(depth) / viewCos) : airNearLimit;
    #endif
}

// Pairs of adjacent samples share one interval only where their density
// and RGB visibility agree. Otherwise the midpoint is a separate knot.
#ifdef TAA_ENABLED
const int airIntervals = 5;
#else
const int airIntervals = 7;
#endif
const int airSteps = 2 * airIntervals;

float airBoundary(float span, int boundary) {
    float u = float(boundary) * (1.0 / float(airSteps));
    return span * (0.25 * u + 0.75 * u * u);
}

// Near field prefixes store scattered radiance and only the extra optical
// depth from neutral valley mist. RGB extinction is analytic at every depth.
ivec2 airPrefixCoord(ivec2 px, int index) {
    return px + renderRes() * ivec2(index & 1, index >> 1);
}

ivec2 airEndCoord(ivec2 px) {
    return px + ivec2(renderRes().x, 0);
}

// TAA reuses the *current* history side only after composition. The two
// other tiles are RCAS output and spare space, never the new-lock tile.
// With temporal reconstruction off, all nine tiles are free. Seven hold
// midpoints and two extend the four ordinary endpoints in diffuseWork.
ivec2 airKnotCoord(ivec2 px, int slot) {
    #ifdef TAA_ENABLED
        ivec2 tile = slot < 3 ? ivec2(frameCounter & 1, slot) : ivec2(2, (slot - 3) * 2);
    #else
        ivec2 tile = ivec2(slot % 3, slot / 3);
    #endif
    return px + displayRes() * tile;
}

#endif

#endif
