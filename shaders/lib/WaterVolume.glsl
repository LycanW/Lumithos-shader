#ifndef LIB_WATER_VOLUME_GLSL
#define LIB_WATER_VOLUME_GLSL
#include "/lib/Water.glsl"
#include "/lib/WaterBeamField.glsl"
#include "/lib/SkyShadow.glsl"
#include "/lib/RasterLighting.glsl"

uniform ivec2 eyeBrightnessSmooth;
uniform vec3 fogColor;
const float deepWaterDistance = 256.0;

struct WaterMedium {
    vec3 extinction;
    vec3 ambient;
    vec3 direct;
    vec3 lightDir;
    float skyAccess;
};

WaterMedium waterMedium(vec3 biomeSrgb, float skyAccess) {
    vec3 ambient = texelFetch(handSkyIrradianceTex, ivec2(2, 1), 0).rgb * skyAccess;
    return WaterMedium(waterExtinction(biomeSrgb), ambient, getDirectLightColor(), getShadowLightDir(), skyAccess);
}

WaterMedium cameraWaterMedium() {
    // The engine's underwater fog colour supplies the local biome hue, not radiance.
    vec3 tint = maxOf(fogColor) > 0.001 ? fogColor / maxOf(fogColor) : vec3(0.25, 0.46, 0.89);
    WaterMedium medium = waterMedium(tint, saturate(float(eyeBrightnessSmooth.y) / 240.0));
    #ifdef DIFFUSE_PATH_TRACING
        // The camera already has a visibility-traced sky hemisphere. A roof
        // should also remove that incident light from the surrounding water.
        medium.ambient = texelFetch(handSkyIrradianceTex, ivec2(2, 0), 0).rgb;
    #endif
    return medium;
}

vec3 waterShadowPosition(vec3 pos) {
    vec3 sp = (shadowProjection * (shadowModelView * vec4(pos, 1.0))).xyz;
    return vec3(distortShadowXY(sp.xy), 0.5 * sp.z) * 0.5 + 0.5;
}

vec4 waterShadowWeights(vec2 uv, out vec2 gatherUV) {
    vec2 p = uv * float(shadowMapResolution) - 0.5;
    vec2 f = fract(p);
    gatherUV = (floor(p) + 1.0) / float(shadowMapResolution);
    return vec4(1.0 - f.x, f.x, f.x, 1.0 - f.x) * vec4(f.y, f.y, 1.0 - f.y, 1.0 - f.y);
}

vec3 waterIncidentLight(vec3 pos, float depth, WaterMedium medium, vec3 beam, vec3 sun, float footprint) {
    vec3 sp = waterShadowPosition(pos);
    float coverage = 1.0 - smoothstep(0.44, 0.5, maxOf(abs(sp - 0.5)));
    coverage *= 1.0 - smoothstep(0.82 * shadowDistance, shadowDistance, length(pos));
    vec3 visibility = vec3(medium.skyAccess);
    if (coverage > 0.0) {
        float zScale = max(shadowScreenZPerBlock(), 1e-6);
        float bias = max(0.015 * zScale, 2e-5);
        float ref = sp.z - bias;
        vec2 uv;
        vec4 w = waterShadowWeights(sp.xy, uv);
        vec4 opaque = textureGather(shadowtex1, uv, 0);
        vec4 entry = textureGather(shadowtex0, uv, 0);
        vec4 taggedWater = 1.0 - step(vec4(0.05), textureGather(shadowcolor0, uv, 3));
        vec4 wet = taggedWater * step(entry + 1e-7, vec4(ref));
        float heightScale = max(medium.lightDir.y, 0.0) / zScale;
        // Interpolate only water depths; a leaf in an adjacent shadow texel
        // must not replace the water level with the canopy height.
        depth += coverage * dot(w * wet, (sp.z - entry) * heightScale - depth);
        vec4 lit = step(vec4(ref), opaque);
        float direct = dot(w, lit);
        #if defined(WATER_CAUSTICS) && defined(LUMITHOS_OVERWORLD)
            if (maxOf(beam) > 0.0) {
                float fieldWeight;
                float gain = waterBeamGain(pos, sun, depth, fieldWeight);
                if (fieldWeight > 0.0) {
                    // Test the sky at the refracted entrance. Still reject
                    // submerged blockers between this sample and the surface.
                    vec3 surface = waterShadowPosition(pos + sun * (depth / sun.y));
                    vec2 sourceUV;
                    vec4 sw = waterShadowWeights(surface.xy, sourceUV);
                    float open = dot(sw, step(vec4(surface.z - bias), textureGather(shadowtex1, sourceUV, 0)));
                    vec4 above = smoothstep(vec4(depth - 0.12), vec4(depth + 0.12), (sp.z - opaque) * heightScale);
                    float submerged = dot(w, mix(lit, vec4(1.0), above));
                    // A wide integration interval cannot resolve a narrow
                    // transverse beam; retain its mean rather than alias it.
                    gain = mix(gain, 1.0, smoothstep(0.85, 3.0, footprint));
                    direct = mix(direct, open * submerged * gain, fieldWeight);
                }
            }
        #endif
        vec3 glassTint = vec3(1.0);
        vec4 glass = (1.0 - taggedWater) * step(entry + 1e-6, opaque) * step(entry + 1e-7, vec4(ref));
        if (dot(w, glass) > 0.0) {
            const vec2 taps[4] = vec2[4](vec2(-0.5, 0.5), vec2(0.5), vec2(0.5, -0.5), vec2(-0.5));
            for (int i = 0; i < 4; ++i) if (glass[i] > 0.0) {
                vec4 color = textureLod(shadowcolor0, uv + taps[i] / float(shadowMapResolution), 0.0);
                glassTint += w[i] * (evalGlassTransmittance(color.rgb, color.a) - 1.0);
            }
        }
        visibility = mix(visibility, direct * glassTint, coverage);
    }
    #if defined(VOLUMETRIC_CLOUDS) && defined(CLOUD_SHADOWS)
        if (maxOf(beam * visibility) > 0.0) visibility *= evalCloudShadow(pos, medium.lightDir);
    #endif
    return medium.ambient * exp(-medium.extinction * (1.4 * depth))
         + beam * visibility * exp(-medium.extinction * (depth / max(sun.y, 0.2)));
}

// The diffuse sky illuminates the water through Snell's window. Integrate
// its phase weight once per sightline instead of treating it as an isotropic
// light surrounding every particle, especially when looking along the bed.
float submergedSkyWeight(float viewY) {
    float rim = sqrt(1.0 - 1.0 / (WATER_IOR * WATER_IOR));
    float radial = sqrt(max(0.0, 1.0 - viewY * viewY));
    float sum = 0.0;
    for (int i = 0; i < 2; ++i) {
        float y = mix(rim, 1.0, i == 0 ? 0.211325 : 0.788675);
        float x = radial * sqrt(1.0 - y * y);
        vec2 offset = x * vec2(0.923880, 0.382683);
        sum += atmoHGPhase(viewY * y + offset.x, 0.64) + atmoHGPhase(viewY * y - offset.x, 0.64)
             + atmoHGPhase(viewY * y + offset.y, 0.64) + atmoHGPhase(viewY * y - offset.y, 0.64);
    }
    return sum * ((2.0 * PI / 8.0) * (1.0 - rim) * WATER_IOR * WATER_IOR * 0.94);
}

// Fixed near intervals shared by short and long rays. Clipping a ray on a
// particle or a stair only changes its final interval.
void waterSegment(vec3 origin, vec3 dir, float distanceInWater, float entryDepth, WaterMedium medium,
                  out vec3 transmission, out vec3 scatter) {
    float d = max(distanceInWater, 0.0);
    transmission = exp(-medium.extinction * d);
    scatter = vec3(0.0);
    if (d <= 0.0 || maxOf(medium.ambient + medium.direct) <= 0.0) return;
    vec3 sun = -refract(-medium.lightDir, vec3(0, 1, 0), 1.0 / WATER_IOR);
    vec3 beam = medium.direct * (0.96 * atmoHGPhase(dot(dir, sun), 0.64));
    #ifdef LUMITHOS_OVERWORLD
        medium.ambient *= submergedSkyWeight(dir.y);
        beam *= max(medium.lightDir.y, 0.0) / sun.y;
    #endif
    vec3 albedo = vec3(0.004, 0.012, 0.009) / medium.extinction;
    vec3 before = vec3(1.0);
    float start = 0.0;
    float limit = min(d, deepWaterDistance);
    float stride = mix(0.75, 5.0, smoothstep(16.0, 64.0, length(origin.xz)));
    float transverse = length(dir.xz - dir.y * sun.xz / sun.y);
    for (int i = 0; i < 36 && start < limit; ++i) {
        float end = min(start + stride, limit);
        float sampleDist = 0.5 * (start + end);
        float depth = max(0.0, entryDepth - dir.y * sampleDist);
        vec3 after = exp(-medium.extinction * end);
        scatter += (before - after) * waterIncidentLight(origin + dir * sampleDist, depth, medium, beam, sun, (end - start) * transverse);
        before = after;
        start = end;
        if (i >= 10) stride *= 1.22;
    }
    scatter *= albedo;
}

// Fog each emitting/covering layer at its own distance. A fully transparent
// particle adds no scatter and cannot punch a clear hole in a fogged backdrop.
void immerseWaterLayer(vec3 view, vec3 layerT, inout vec3 radiance) {
    float d = length(view);
    vec3 dir = mat3(gbufferModelViewInverse) * view / max(d, 1e-5);
    vec3 T, L;
    vec3 eye = gbufferModelViewInverse[3].xyz;
    float depth = 0.0;
    #if defined(WATER_CAUSTICS) && defined(LUMITHOS_OVERWORLD)
        depth = max(0.0, waterColumnHeight(waterHeightCell(eye.xz)) - eye.y);
    #endif
    waterSegment(eye, dir, d, depth, cameraWaterMedium(), T, L);
    radiance = radiance * T + (1.0 - layerT) * L;
}
#endif
