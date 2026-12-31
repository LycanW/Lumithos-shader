
// Pass: Hillaire 2020 Non-Linear Horizon-Focused Sky-View LUT (192 x 108)
// Integrates Sun + Moon single & multi-scattering through Rayleigh + Mie + Ozone + Rain Overcast.
#define STAGE_ATMO_SKY_WRITE
#include "/program/IrisBindings.glsl"
#include "/lib/environment/Atmosphere.glsl"

#if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1
#define NUBIS_WRITE_DOMAIN
#include "/lib/environment/NubisDomain.glsl"
#endif

layout(local_size_x = 8, local_size_y = 8) in;
const ivec3 workGroups = ivec3(24, 14, 1); // covers 192 x 112 >= 192 x 108

vec3 skyLightScatter(AtmoSegment segment, vec2 phase, float radius, float mu) {
    float visibility = atmoHitsGround(radius, mu) ? 0.0 : atmoWeatherLight(radius - ATMO_BOTTOM_R);
    return atmoLightScatter(segment, phase, radius, mu, mu, visibility);
}

// The camera radius, celestial direction and transmittance table are frame inputs.
// Publish the direct irradiance once, before prepare and all material passes.
vec3 cameraSunlight() {
    vec3 sunDir = getSunDir();
    float camR = atmoCameraRadius();
    float rainAtten = atmoWeatherLight(camR - ATMO_BOTTOM_R);

    bool night = isNight();
    float mu = night ? -sunDir.y : sunDir.y;
    float horizonFade = smoothstep(0.0, night ? 0.06 : 0.045, mu);
    if (horizonFade <= 1e-4) return vec3(0.0);
    vec3 trans = sampleAtmoTransmittance(camR, max(mu, 0.0));
    vec3 irradiance = night ? ATMO_MOON_IRRADIANCE : ATMO_SUN_IRRADIANCE;
    return irradiance * trans * (horizonFade * rainAtten);
}

// Finite sight lines share the camera medium. Only the optical path is
// compressed (15 m of air per block); world altitudes stay in metres.
void publishCameraAir() {
    const float opticalScale = 0.015 * float(FOG_DENSITY);
    float radius = atmoCameraRadius();
    AtmoSegment medium = atmoSegment(radius - ATMO_BOTTOM_R, 0.0);
    float sunY = getSunDir().y;
    vec3 multi = ATMO_SUN_IRRADIANCE  * sampleAtmoMultiScatter(radius,  sunY)
               + ATMO_MOON_IRRADIANCE * sampleAtmoMultiScatter(radius, -sunY);
    lumiFrame.airRayleigh = vec4(medium.rayleigh * opticalScale, 0.0);
    lumiFrame.airMie = vec4(medium.mie * opticalScale, 0.0);
    lumiFrame.airExtinction = vec4(medium.extinction * opticalScale, 0.0);
    lumiFrame.airAmbient = vec4((medium.rayleigh + medium.mie) * opticalScale * multi, 0.0);
}

void main() {
    ivec2 px = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(px, ATMO_SKY_RES))) return;
    if (all(equal(px, ivec2(0)))) {
        lumiFrame.sunlight = vec4(cameraSunlight(), 0.0);
        #ifdef AERIAL_PERSPECTIVE
            publishCameraAir();
        #endif
    }

    #if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1
    if (all(equal(px, ivec2(0)))) {
        int slot = frameCounter % cloudFrames;
        NubisViewFrame prev = nubisFrames[(slot + cloudFrames - 1) % cloudFrames];
        bool consecutive = frameCounter != 0 && prev.viewport.z == frameCounter - 1;
        int elapsed = nubisElapsedTicks(prev);
        bool clockJump = abs(elapsed) > 20;
        vec2 angles = vec2(sunAngle, shadowAngle);
        // Iris interpolates celestial angles between ticks. Track every new lighting
        // sample throughout the discontinuous tick, including the first tick after it.
        bool tracking = consecutive && prev.clockTransition != 0;
        bool relit = tracking && any(notEqual(angles, prev.skyAngles));
        bool trackNext = !consecutive || clockJump || (tracking && elapsed == 0);
        // Angular sites carry solar and lunar transport independently. A change
        // of shadow-map owner does not invalidate the cloud volume.
        float previousHeight = float(prev.cameraDay.y) + prev.fractionTime.y;
        vec3 move = vec3(cameraPositionInt - previousCameraPositionInt) + cameraPositionFract - previousCameraPositionFract;
        nubisDomeRefresh = int(!consecutive || clockJump || relit ||
            any(notEqual(prev.viewport.xy, renderRes())) || nubisFullDome(previousHeight) != nubisFullDome(cameraPosition.y) ||
            dot(move, move) > 4096.0);
        nubisFrames[slot] = NubisViewFrame(angles, int(trackNext),
            ivec4(cameraPositionInt, worldDay), vec4(cameraPositionFract, float(worldTime)),
            ivec4(renderRes(), frameCounter, nubisDomeRefresh != 0 ? frameCounter : prev.viewport.w));
    }
    if (px.y == 0 && px.x < nubisBasis.length()) nubisWriteOrigin(px.x);
    #endif

    vec2 uv = (vec2(px) + 0.5) / vec2(ATMO_SKY_RES);
    vec3 sunDir = getSunDir();
    vec3 moonDir = -sunDir;
    vec3 rayDir = atmoSkyUVToDir(uv, sunDir);

    float camR = atmoCameraRadius();
    vec3 pos = vec3(0.0, camR, 0.0);

    // The depth buffer supplies the terrain silhouette. Below the astronomical
    // horizon, continue the sky optical path instead of reusing one tangent
    // sample for every downward direction. Keep the true scattering angle so
    // this continuation never mirrors the sun or moon's forward-scatter halo.
    float mu = atmoSkyMu(camR, rayDir.y);
    vec2 azimuth = length(rayDir.xz) > 1e-6 ? normalize(rayDir.xz) : vec2(1.0, 0.0);
    vec2 horizontal = azimuth * sqrt(max(1.0 - mu*mu, 0.0));
    vec3 traceDir = vec3(horizontal.x, mu, horizontal.y);
    vec2 air = atmoAirInterval(camR, mu);
    float tMax = air.y - air.x;

    vec3 skyLum = vec3(0.0);
    if (tMax > 0.0) {
        vec2 sunPhase = atmoLightPhase(rayDir, sunDir);
        vec2 moonPhase = atmoLightPhase(rayDir, moonDir);

        const int STEPS = 32;
        vec3 throughput = vec3(1.0);
        float prevT = 0.0;

        for (int i = 0; i < STEPS; ++i) {
            // Quadratic step spacing concentrates resolution near the observer and low-altitude Mie/Ozone layers!
            float u1 = float(i + 1) / float(STEPS);
            float t1 = tMax * (u1 * u1);
            float dt = max(t1 - prevT, 1e-5);
            float tMid = 0.5 * (prevT + t1);
            prevT = t1;

            vec3 p = pos + traceDir * (air.x + tMid);
            float ri;
            vec3 up;
            AtmoSegment segment = atmoRaySegment(p, dt, ri, up);
            vec3 integ = atmoSegmentIntegral(segment);
            vec3 inScatter = skyLightScatter(segment, sunPhase, ri, dot(up, sunDir)) * ATMO_SUN_IRRADIANCE;
            inScatter += skyLightScatter(segment, moonPhase, ri, dot(up, moonDir)) * ATMO_MOON_IRRADIANCE;

            skyLum += throughput * inScatter * integ;
            throughput *= segment.transmittance;
        }

        // Subtle dark-sky airglow floor at midnight so deep moonless skies stay naturally luminous (never 0.000).
        float zenithFactor = saturate(rayDir.y * 0.5 + 0.5);
        vec3 airglow = mix(vec3(0.0045, 0.0070, 0.0135), vec3(0.0020, 0.0038, 0.0095), zenithFactor);
        skyLum += airglow * throughput * (1.0 - smoothstep(1.0, 80.0, camR - ATMO_BOTTOM_R));

        // Gentle soft darkening only when looking far downward into the void (zero seam at horizon!).
        if (rayDir.y < 0.0) {
            skyLum *= mix(1.0, 0.50, smoothstep(0.0, 0.85, -rayDir.y));
        }
    }

    // Rainy overcast sky coupling: softly veils the clear sky with cool moody cloud-deck scattering.
    if (rainStrength > 1e-3) {
        float dayFactor = smoothstep(-0.08, 0.18, sunDir.y);
        vec3 overcastZenith = mix(vec3(0.006, 0.009, 0.014), vec3(0.16, 0.19, 0.24), dayFactor);
        vec3 overcastHoriz  = mix(vec3(0.010, 0.014, 0.020), vec3(0.28, 0.31, 0.36), dayFactor);
        float h = pow(1.0 - saturate(rayDir.y), 3.0);
        vec3 overcast = mix(overcastZenith, overcastHoriz, h);
        float localWeather = 1.0 - smoothstep(1.0, 12.0, camR - ATMO_BOTTOM_R);
        skyLum = mix(skyLum, overcast, rainStrength * 0.62 * localWeather);
    }

    skyLum = max(skyLum, vec3(0.0));
    if (any(isnan(skyLum)) || any(isinf(skyLum))) skyLum = vec3(0.0);
    imageStore(atmoSkyImg, px, vec4(skyLum, 1.0));
}
