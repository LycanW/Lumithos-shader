#ifndef LUMI_CLOUD_LIGHTING_GLSL
#define LUMI_CLOUD_LIGHTING_GLSL

// Horizontal coordinates relative to the observer, absolute world Y.
// Rationalize the curvature term to retain sub-block height precision.
float cloudAltitudeAt(vec3 p) {
    float axis = atmoRadiusAtWorldZero + p.y;
    float radius = length(vec3(p.x, axis, p.z));
    return p.y + dot(p.xz, p.xz) / (radius + axis);
}

vec3 cloudUpAt(vec3 p) {
    return normalize(vec3(p.x, atmoRadiusAtWorldZero + p.y, p.z));
}

struct CloudBeam {
    vec3 direction;
    float fraction;
};

struct CloudSky {
    CloudBeam sun;
    CloudBeam moon;
    float radius;
    float sunWeight;
};

struct CloudLight {
    vec3 sun;
    vec3 moon;
};

// The horizon cuts a circular segment out of a finite emitter. Use the
// segment's area for flux and its centroid for transmittance and self-shadow.
CloudBeam cloudBeam(vec3 axis, vec3 up, float mu, float horizon, float cosineRadius) {
    float height = mu - horizon;
    float halfWidth = sqrt((1.0 - cosineRadius * cosineRadius) * max(1.0 - mu * mu, 0.0));
    if (height >= halfWidth) return CloudBeam(axis, 1.0);
    if (height <= -halfWidth) return CloudBeam(axis, 0.0);
    float x = clamp(height / halfWidth, -1.0, 1.0);
    float y = sqrt(max(0.0, 1.0 - x * x));
    float area = acos(-x) + x * y;
    float center = min((2.0 / 3.0) * y * y * y / max(area, 1e-7), 1.0);
    vec3 tangent = up - axis * mu;
    vec3 direction = normalize(axis + tangent * (halfWidth * center / (1.0 - mu * mu)));
    return CloudBeam(direction, saturate(area * INV_PI));
}

CloudSky cloudSkyAt(vec3 p, vec3 sunDir) {
    float r = atmoRadiusAtWorldHeight(cloudAltitudeAt(p));
    float horizon = atmoHorizonCos(r);
    vec3 up = cloudUpAt(p);
    float mu = dot(up, sunDir);
    return CloudSky(cloudBeam(sunDir, up, mu, horizon, sunCosRadius),
                    cloudBeam(-sunDir, up, -mu, horizon, moonCosRadius),
                    r, smoothstep(horizon, -horizon, mu));
}

vec3 cloudIncident(float radius, float mu, vec3 power) {
    if (atmoHitsGround(radius, mu)) return vec3(0.0);
    return power * sampleAtmoTransmittance(radius, mu) * atmoWeatherLight(radius - ATMO_BOTTOM_R);
}

CloudLight cloudIrradiance(CloudSky sky, vec3 up) {
    vec3 sun = vec3(0.0), moon = vec3(0.0);
    if (sky.sun.fraction > 0.0)
        sun = cloudIncident(sky.radius, dot(up, sky.sun.direction), ATMO_SUN_IRRADIANCE) * sky.sun.fraction;
    if (sky.moon.fraction > 0.0)
        moon = cloudIncident(sky.radius, dot(up, sky.moon.direction), ATMO_MOON_IRRADIANCE) * sky.moon.fraction;
    return CloudLight(sun, moon);
}

CloudLight cloudLightAt(vec3 p, vec3 sunDir) {
    return cloudIrradiance(cloudSkyAt(p, sunDir), cloudUpAt(p));
}

#endif
