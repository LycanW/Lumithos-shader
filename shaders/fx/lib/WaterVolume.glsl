#ifndef LIB_WATER_VOLUME_GLSL
#define LIB_WATER_VOLUME_GLSL
#include "/fx/lib/Water.glsl"
#include "/fx/lib/WaterBeamField.glsl"
#include "/fx/lib/SkyShadow.glsl"
#include "/fx/lib/RasterLighting.glsl"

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

#if defined(WATER_CAUSTICS) && defined(LUMITHOS_OVERWORLD)
// Bilinear query of the geometric water surface height around camera-relative xz.
// Returns coverage in [0, 1] and the averaged water surface Y above posY.
float sampleWaterSurfaceY(vec2 xz, float posY, out float surfaceY) {
    vec2 column = xz + cameraPositionFract.xz + 31.5;
    ivec2 c = ivec2(floor(column));
    vec2 f = fract(column);
    vec4 w = vec4(
        (1.0 - f.x) * (1.0 - f.y),
        f.x * (1.0 - f.y),
        (1.0 - f.x) * f.y,
        f.x * f.y
    );
    vec4 h = vec4(
        waterColumnHeight(c),
        waterColumnHeight(c + ivec2(1, 0)),
        waterColumnHeight(c + ivec2(0, 1)),
        waterColumnHeight(c + ivec2(1, 1))
    );
    vec4 valid = step(vec4(noWaterHeight + 1.0), h) * step(vec4(posY - 0.15), h);
    float mask = dot(w, valid);
    surfaceY = mask > 1e-4 ? dot(w * valid, h) / mask : noWaterHeight;
    return mask;
}
#endif

// Smooth analytical Beer-Lambert water attenuation and single scattering.
// Underwater caustic shafts are evaluated separately by traceUnderwaterGodrays().
void waterSegment(vec3 origin, vec3 dir, float distanceInWater, float entryDepth, WaterMedium medium,
                  out vec3 transmission, out vec3 scatter) {
    float d = max(distanceInWater, 0.0);
    transmission = exp(-medium.extinction * d);
    scatter = vec3(0.0);
    if (d <= 0.0 || maxOf(medium.ambient + medium.direct) <= 0.0) return;

    vec3 sun = -refract(-medium.lightDir, vec3(0.0, 1.0, 0.0), 1.0 / WATER_IOR);
    float VdotSun = dot(dir, sun);
    float dirScatter = 0.18 + 2.4 * atmoHGPhase(VdotSun, 0.52);
    float rainDamp = 1.0 - wetness * 0.6;
    vec3 depthAtten = exp(-medium.extinction * max(entryDepth, 0.0));

    vec3 scatterAlbedo = vec3(0.0045, 0.0135, 0.0165) / max(medium.extinction, vec3(1e-4));
    float verticalGrad = clamp(dir.y * 0.4 + 0.6, 0.25, 1.0);
    vec3 ambientTerm = medium.ambient * (INV_PI * verticalGrad);
    vec3 directTerm = medium.direct * (dirScatter * medium.skyAccess * rainDamp * max(medium.lightDir.y, 0.0) * 0.24);
    scatter = scatterAlbedo * depthAtten * (ambientTerm + directTerm) * (1.0 - transmission);
}

// Dedicated short-range underwater light shafts driven by refracted sunlight entering
// the water surface and wave-focused caustic flux. Only active when isEyeInWater == 1.
vec3 traceUnderwaterGodrays(vec3 origin, vec3 dir, float maxDist, ivec2 px) {
    #ifndef LUMITHOS_OVERWORLD
        return vec3(0.0);
    #else
    const float range = 20.0;
    float endLength = min(maxDist, range);
    if (endLength <= 0.05) return vec3(0.0);

    WaterMedium medium = cameraWaterMedium();
    vec3 lightDir = medium.lightDir;
    vec3 directCol = medium.direct;
    if (lightDir.y <= 0.02 || maxOf(directCol) <= 1e-4) return vec3(0.0);

    vec3 sun = -refract(-lightDir, vec3(0.0, 1.0, 0.0), 1.0 / WATER_IOR);
    float phase = atmoHGPhase(dot(dir, sun), 0.65);

    #ifdef TAA_ENABLED
        const int steps = 12;
        float noise = sampleBlueNoiseRG(px, frameCounter).y;
    #else
        const int steps = 16;
        float noise = (float(bayer256(px)) + 0.5) * (1.0 / 256.0);
    #endif

    float rSteps = 1.0 / float(steps);
    float rayIncrement = endLength * rSteps;
    float rayLength = rayIncrement * noise;

    float zScale = max(shadowScreenZPerBlock(), 1e-6);
    float bias = max(0.015 * zScale, 2e-5);
    float heightScale = max(lightDir.y, 0.0) / zScale;

    #ifdef WATER_CAUSTICS
        float eyeSurfaceY = noWaterHeight;
        sampleWaterSurfaceY(origin.xz, origin.y, eyeSurfaceY);
    #endif

    vec3 beamSum = vec3(0.0);
    for (int i = 0; i < steps; ++i, rayLength += rayIncrement) {
        vec3 pos = origin + dir * rayLength;
        float vis = 0.0;
        float depth = 0.0;
        float caustics = 0.28;
        vec3 cloudQueryPos = pos;

        #ifdef WATER_CAUSTICS
            float localSurfaceY;
            float localMask = sampleWaterSurfaceY(pos.xz, pos.y, localSurfaceY);
            float estSurfaceY = localMask > 0.05 ? localSurfaceY : eyeSurfaceY;
            if (estSurfaceY <= noWaterHeight + 1.0 || pos.y >= estSurfaceY + 0.05) continue;

            // Trace back along the refracted sun ray to the water entry point so surface
            // shadows (shorelines, bridges, trees, clouds) and wave caustics share the
            // exact same refracted direction coming from the water surface.
            depth = max(estSurfaceY - pos.y, 0.0);
            vec2 entryXZ = pos.xz + sun.xz * (depth / max(sun.y, 0.2));
            float entryY;
            float entryMask = sampleWaterSurfaceY(entryXZ, pos.y, entryY);
            if (entryMask <= 1e-4) continue;

            depth = max(entryY - pos.y, 0.0);
            entryXZ = pos.xz + sun.xz * (depth / max(sun.y, 0.2));
            vec3 entryPos = vec3(entryXZ.x, entryY + 0.06, entryXZ.y);
            cloudQueryPos = entryPos;

            vec3 sp = waterShadowPosition(entryPos);
            if (any(lessThan(sp, vec3(0.0))) || any(greaterThan(sp, vec3(1.0)))) continue;

            vec2 gatherUV;
            vec4 w = waterShadowWeights(sp.xy, gatherUV);
            vec4 opaque = textureGather(shadowtex1, gatherUV, 0);
            vis = entryMask * dot(w, step(vec4(sp.z - bias), opaque));
            if (vis <= 1e-4) continue;

            float fieldWeight = 0.0;
            float gain = waterBeamGain(pos, sun, depth, fieldWeight);
            float filament = clamp(max(gain - 0.55, 0.0) * 0.85 + 0.04, 0.0, 1.4);
            caustics = mix(0.28, filament, fieldWeight);
        #else
            vec3 sp = waterShadowPosition(pos);
            if (any(lessThan(sp, vec3(0.0))) || any(greaterThan(sp, vec3(1.0)))) continue;

            float ref = sp.z - bias;
            vec2 gatherUV;
            vec4 w = waterShadowWeights(sp.xy, gatherUV);
            vec4 opaque = textureGather(shadowtex1, gatherUV, 0);
            vec4 entry = textureGather(shadowtex0, gatherUV, 0);
            vec4 taggedWater = 1.0 - step(vec4(0.05), textureGather(shadowcolor0, gatherUV, 3));

            vec4 wetMask = taggedWater * step(entry + 1e-7, vec4(ref));
            vis = dot(w, wetMask * step(vec4(ref), opaque));
            if (vis <= 1e-4) continue;

            float wetWeight = dot(w, wetMask);
            depth = wetWeight > 1e-4
                ? max(0.0, dot(w * wetMask, (sp.z - entry) * heightScale) / wetWeight)
                : 0.0;
        #endif

        #if defined(VOLUMETRIC_CLOUDS) && defined(CLOUD_SHADOWS)
            vis *= evalCloudShadow(cloudQueryPos, lightDir);
        #endif

        float rangeFade = 1.0 - smoothstep(range * 0.65, range, rayLength);
        float kernel = (vis * caustics * rangeFade * rayIncrement) / (rayLength * 0.25 + 0.45);
        vec3 atten = exp(-medium.extinction * (rayLength + depth / max(sun.y, 0.2)));
        beamSum += atten * kernel;
    }

    // Air-to-water Fresnel transmission reduces submerged sunlight smoothly near sunset.
    float fresnelAir = 0.02 + 0.98 * pow(1.0 - saturate(lightDir.y), 5.0);
    float surfaceTransmit = 1.0 - fresnelAir;
    vec3 scatterAlbedo = vec3(0.0045, 0.0135, 0.0165) / max(medium.extinction, vec3(1e-4));
    float globalCloudShadow = (1.0 - wetness * 0.85) * surfaceTransmit;
    return directCol * scatterAlbedo * beamSum * (phase * 0.015 * globalCloudShadow);
    #endif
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
        float surfaceY = waterColumnHeight(waterHeightCell(eye.xz));
        if (surfaceY > noWaterHeight + 1.0) depth = max(0.0, surfaceY - eye.y);
    #endif
    waterSegment(eye, dir, d, depth, cameraWaterMedium(), T, L);
    radiance = radiance * T + (1.0 - layerT) * L;
}
#endif
