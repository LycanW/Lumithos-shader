#ifndef LIB_ATMOSPHERE_GLSL
#define LIB_ATMOSPHERE_GLSL

#include "/lib/surface/EyeLightmap.glsl"

#include "/lib/environment/DimensionEnvironment.glsl"
#include "/lib/compat/DistantDepth.glsl"

// ============================================================================
// Physically-Based Spherical Atmosphere (Hillaire 2020):
// - 3-Media Optical Model: Rayleigh + Cornette-Shanks Mie + 25km Ozone Band
// - Real-Time Precomputed LUTs: Transmittance (256x64), Multi-Scattering (32x32),
//   Non-Linear Horizon-Focused Sky-View (192x108)
// - Physical Sun Disc (limb darkening + exact transmittance), Lunar Disc,
//   Atmospheric-Extincted Stars + Milky Way, Weather Coupling & Aerial Perspective
// ============================================================================

const float ATMO_BOTTOM_R = 6360.0; // Earth radius (km)
const float ATMO_TOP_R    = 6460.0; // Top of atmosphere (km, 100 km thick)
const float ATMO_H_RAYLEIGH = 8.0;  // Rayleigh scale height (km)
const float ATMO_H_MIE      = 1.2;  // Mie aerosol scale height (km)

const vec3 ATMO_RAYLEIGH_SCATTER = vec3(5.802e-3, 13.558e-3, 33.100e-3);
const vec3 ATMO_OZONE_ABSORB     = vec3(0.650e-3,  1.881e-3,  0.085e-3);
const vec3 ATMO_GROUND_ALBEDO    = vec3(0.18, 0.20, 0.16);

// Radiometric solar/lunar top-of-atmosphere irradiance calibrated to Lumithos HDR exposure.
const vec3 ATMO_SUN_IRRADIANCE  = vec3(1.00, 0.96, 0.91) * 6.0;
const vec3 ATMO_MOON_IRRADIANCE = vec3(0.62, 0.78, 1.00) * 0.11;

const ivec2 ATMO_TRANS_RES = ivec2(256, 64);
const ivec2 ATMO_MULTI_RES = ivec2(32, 32);
const vec2 ATMO_MULTI_RADII = vec2(ATMO_BOTTOM_R + 0.05, ATMO_TOP_R - 0.05);
const ivec2 ATMO_SKY_RES   = ivec2(192, 108);

const float ATMO_SEA_LEVEL_Y = 62.0;
const float ATMO_SEA_LEVEL_KM = 0.25;
const float ATMO_KM_PER_BLOCK = 0.001;

#if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1
#include "/lib/environment/NubisLowPreset.glsl"
const float nubisPlanetGroundY = ATMO_SEA_LEVEL_Y - ATMO_SEA_LEVEL_KM / ATMO_KM_PER_BLOCK;
const float nubisRadiusAtWorldZero = ATMO_BOTTOM_R / ATMO_KM_PER_BLOCK - nubisPlanetGroundY;
const float nubisTraceDistance = 80000.0;

bool nubisFullDome(float cameraY) {
    // At the range limit, even a horizontal ray gains altitude above the curved surface.
    // If it can reach the cloud base, downward rays can also see part of the layer.
    float baseDifference = nubisBaseHeight - cameraY;
    return baseDifference * (2.0 * nubisRadiusAtWorldZero + nubisBaseHeight + cameraY)
        <= nubisTraceDistance * nubisTraceDistance;
}
#endif

float atmoRadiusAtWorldHeight(float worldY) {
    float altitudeKm = max(0.15, ATMO_SEA_LEVEL_KM + (worldY - ATMO_SEA_LEVEL_Y) * ATMO_KM_PER_BLOCK);
    return ATMO_BOTTOM_R + altitudeKm;
}

float atmoCameraRadius() {
    return atmoRadiusAtWorldHeight(cameraPosition.y);
}

// Keep the lower-sky continuation around playable terrain. At high altitude
// the real downward ray must be able to cross the atmospheric limb.
float atmoSkyMu(float r, float mu) {
    return mix(abs(mu), mu, smoothstep(1.0, 12.0, r - ATMO_BOTTOM_R));
}

float atmoImpact(float r, float mu) {
    return r * sqrt(max((1.0 - mu) * (1.0 + mu), 0.0));
}

float atmoHalfChord(float radius, float impact) {
    return sqrt((radius - impact) * (radius + impact));
}

float atmoHorizonCos(float r) {
    return -sqrt(max((r - ATMO_BOTTOM_R) * (r + ATMO_BOTTOM_R), 0.0)) / r;
}

// Distances in km along the forward ray, clipped to air before solid ground.
// Computing the impact parameter avoids cancellation for distant observers.
vec2 atmoAirInterval(float r, float mu) {
    float impact = atmoImpact(r, mu);
    if (impact >= ATMO_TOP_R) return vec2(0.0);
    float mid = -r * mu;
    float halfChord = atmoHalfChord(ATMO_TOP_R, impact);
    float entry = max(0.0, mid - halfChord);
    float exitDist = mid + halfChord;
    if (mu < 0.0 && impact < ATMO_BOTTOM_R)
        exitDist = mid - atmoHalfChord(ATMO_BOTTOM_R, impact);
    return vec2(entry, max(entry, exitDist));
}

float atmoSphereDiscriminant(float r, float mu, float sphereR) {
    return r * r * (mu * mu - 1.0) + sphereR * sphereR;
}

// Nearest forward intersection, including a ray starting on the surface.
float atmoFirstSphereHit(float mid, float disc) {
    if (disc < 0.0) return -1.0;
    float s = sqrt(max(disc, 0.0));
    float t0 = mid - s;
    float t1 = mid + s;
    if (t0 >= 0.0) return t0;
    return (t1 >= 0.0) ? t1 : -1.0;
}

float atmoRaySphereDist(float r, float mu, float sphereR) {
    return atmoFirstSphereHit(-r * mu, atmoSphereDiscriminant(r, mu, sphereR));
}

float atmoRaySphereDist3D(vec3 pos, vec3 dir, float sphereR) {
    float b = dot(pos, dir);
    float c = dot(pos, pos) - sphereR * sphereR;
    return atmoFirstSphereHit(-b, b * b - c);
}

bool atmoHitsGround(float r, float mu) {
    return (mu < 0.0) && (atmoSphereDiscriminant(r, mu, ATMO_BOTTOM_R) >= 0.0);
}

// Evaluate local scattering & extinction coefficients (km^-1) at altitude altKm above ATMO_BOTTOM_R.
void atmoSampleMedium(float altKm, float rain,
                      out vec3 scatterR, out vec3 scatterM, out vec3 extinction) {
    float h = max(altKm, 0.0);
    float dR = exp(-h / ATMO_H_RAYLEIGH);
    float dM = exp(-h / ATMO_H_MIE);
    float dO = max(0.0, 1.0 - abs(h - 25.0) / 15.0);

    float mieBoost = mix(1.0, 4.2, rain);
    vec3 mieScatBase = vec3(3.996e-3) * mieBoost;
    vec3 mieAbsBase  = vec3(mix(4.400e-3, 1.600e-3, rain)) * mieBoost;

    scatterR   = ATMO_RAYLEIGH_SCATTER * dR;
    scatterM   = mieScatBase * dM;
    extinction = scatterR + (mieScatBase + mieAbsBase) * dM + ATMO_OZONE_ABSORB * dO;
}

// A homogeneous segment, independent of how the integrator chooses its endpoints.
struct AtmoSegment {
    vec3 rayleigh;
    vec3 mie;
    vec3 extinction;
    vec3 transmittance;
};

AtmoSegment atmoSegment(float altitude, float lengthKm) {
    AtmoSegment segment;
    atmoSampleMedium(altitude, rainStrength, segment.rayleigh, segment.mie, segment.extinction);
    segment.transmittance = exp(-segment.extinction * lengthKm);
    return segment;
}

AtmoSegment atmoRaySegment(vec3 p, float lengthKm, out float radius, out vec3 up) {
    radius = length(p);
    up = p / max(radius, 1e-4);
    return atmoSegment(radius - ATMO_BOTTOM_R, lengthKm);
}

vec3 atmoSegmentIntegral(AtmoSegment segment) {
    return (1.0 - segment.transmittance) / max(segment.extinction, vec3(1e-7));
}

float atmoRayleighPhase(float cosTheta) {
    return (3.0 / (16.0 * PI)) * (1.0 + cosTheta * cosTheta);
}

float phaseAngularTerm(float cosTheta, float g) {
    return max(1.0 + g * g - 2.0 * g * cosTheta, 1e-4);
}

float atmoHGPhase(float cosTheta, float g) {
    float g2 = g * g;
    float denom = phaseAngularTerm(cosTheta, g);
    return (1.0 - g2) / (4.0 * PI * denom * sqrt(denom));
}

// Dual-lobe Mie phase: crisp forward solar aureole + subtle anti-solar horizon backscatter.
float atmoMiePhase(float cosTheta, float rain) {
    float gFwd = mix(0.80, 0.58, rain);
    return 0.86 * atmoHGPhase(cosTheta, gFwd) + 0.14 * atmoHGPhase(cosTheta, -0.32);
}

vec2 atmoLightPhase(vec3 ray, vec3 lightDir) {
    float cosine = dot(ray, lightDir);
    return vec2(atmoRayleighPhase(cosine), atmoMiePhase(cosine, rainStrength));
}

// ---- Exact Hillaire 2020 Horizon-Focused Transmittance LUT Mapping ----
const float ATMO_TRANS_HORIZON = sqrt(max(ATMO_TOP_R * ATMO_TOP_R - ATMO_BOTTOM_R * ATMO_BOTTOM_R, 1e-4));

vec2 atmoTransParamsToUV(float r, float mu) {
    float H = ATMO_TRANS_HORIZON;
    float rho = sqrt(max(r * r - ATMO_BOTTOM_R * ATMO_BOTTOM_R, 0.0));
    float disc = atmoSphereDiscriminant(r, mu, ATMO_TOP_R);
    float d = max(0.0, -r * mu + sqrt(max(disc, 0.0)));
    float dMin = ATMO_TOP_R - r;
    float dMax = rho + H;
    float u = (d - dMin) / max(dMax - dMin, 1e-4);
    float v = rho / H;
    return clamp(vec2(u, v), vec2(0.0), vec2(1.0));
}

void atmoTransUVToParams(vec2 uv, out float r, out float mu) {
    float H = ATMO_TRANS_HORIZON;
    float rho = H * uv.y;
    r = sqrt(rho * rho + ATMO_BOTTOM_R * ATMO_BOTTOM_R);
    float dMin = ATMO_TOP_R - r;
    float dMax = rho + H;
    float d = dMin + uv.x * (dMax - dMin);
    mu = (d <= 1e-4) ? 1.0 : ((H * H - rho * rho - d * d) / max(2.0 * r * d, 1e-4));
    mu = clamp(mu, -1.0, 1.0);
}

vec2 atmoClampTexelUV(vec2 uv, ivec2 res) {
    vec2 halfTexel = 0.5 / vec2(res);
    return clamp(uv, halfTexel, 1.0 - halfTexel);
}

#ifndef STAGE_ATMO_TRANS_WRITE
vec3 sampleAtmoTransmittance(float r, float mu) {
    if (r >= ATMO_TOP_R) {
        if (mu >= 0.0) return vec3(1.0);
        float impact = atmoImpact(r, mu);
        if (impact >= ATMO_TOP_R) return vec3(1.0);
        if (impact < ATMO_BOTTOM_R) return vec3(0.0);
        mu = -atmoHalfChord(ATMO_TOP_R, impact) / ATMO_TOP_R;
        r = ATMO_TOP_R;
    }
    vec2 uv = atmoClampTexelUV(atmoTransParamsToUV(r, mu), ATMO_TRANS_RES);
    return max(textureLod(atmoTransTex, uv, 0.0).rgb, vec3(0.0));
}
#endif

#ifndef STAGE_ATMO_MULTI_WRITE
vec3 sampleAtmoMultiScatter(float r, float sunMu) {
    vec2 uv = vec2(0.5 + 0.5 * sunMu,
                   (r - ATMO_MULTI_RADII.x) / (ATMO_MULTI_RADII.y - ATMO_MULTI_RADII.x));
    uv = atmoClampTexelUV(uv, ATMO_MULTI_RES);
    return max(textureLod(atmoMultiTex, uv, 0.0).rgb, vec3(0.0));
}
#endif

#if !defined(STAGE_ATMO_TRANS_WRITE) && !defined(STAGE_ATMO_MULTI_WRITE)
// Direct visibility varies by caller. Multiple scattering always uses the unclamped light direction.
vec3 atmoLightScatter(AtmoSegment segment, vec2 phase, float radius, float mu,
                      float directMu, float visibility) {
    vec3 singleScatter = vec3(0.0);
    if (visibility > 1e-4) {
        vec3 direct = segment.rayleigh * phase.x + segment.mie * phase.y;
        singleScatter = direct * sampleAtmoTransmittance(radius, directMu) * visibility;
    }
    vec3 total = segment.rayleigh + segment.mie;
    return singleScatter + total * sampleAtmoMultiScatter(radius, mu);
}
#endif

float skyPixelAngle() {
    return max(2.0 / (abs(gbufferProjection[0][0]) * screenSize().x),
               2.0 / (abs(gbufferProjection[1][1]) * screenSize().y));
}

// Use the same azimuth at the zenith for both directions of the LUT mapping.
vec2 atmoSunHorizontal(vec3 sunDir) {
    float len = length(sunDir.xz);
    return len > 1e-4 ? sunDir.xz / len : vec2(1.0, 0.0);
}

float skyElevationUV(float y, bool fullSphere) {
    float elev = asin(clamp(y, -1.0, 1.0));
    float v = sqrt(abs(elev) * (2.0 / PI));
    return fullSphere ? 0.5 + 0.5 * sign(elev) * v : (elev < 0.0 ? 0.0 : v);
}

// ---- Sun-Symmetric Non-Linear Horizon-Focused Sky-View LUT Mapping ----
// Azimuth symmetry phi in [0, PI] doubles angular resolution and removes any +-PI seam!
vec2 atmoDirToSkyUV(vec3 dir, vec3 sunDir) {
    float v = skyElevationUV(dir.y, true);

    vec2 sunH = atmoSunHorizontal(sunDir);

    vec2 dirXZ = dir.xz;
    float dirXZLen = length(dirXZ);
    float cosPhi = (dirXZLen > 1e-4) ? clamp(dot(dirXZ / dirXZLen, sunH), -1.0, 1.0) : 1.0;
    float u = acos(cosPhi) * INV_PI;
    return vec2(u, v);
}

vec3 atmoSkyUVToDir(vec2 uv, vec3 sunDir) {
    float vSign = (uv.y >= 0.5) ? 1.0 : -1.0;
    float vRel = (uv.y - 0.5) * 2.0;
    float elev = vSign * (vRel * vRel) * HALF_PI;

    float cosE = cos(elev);
    float sinE = sin(elev);
    float phi = clamp(uv.x, 0.0, 1.0) * PI;

    vec2 fwd = atmoSunHorizontal(sunDir);
    vec2 right = vec2(-fwd.y, fwd.x);
    vec2 horiz = fwd * cos(phi) + right * sin(phi);
    return normalize(vec3(horiz.x * cosE, sinE, horiz.y * cosE));
}

// ---- Procedural Stars + Subtle Galactic Band & Lunar Surface Detail ----
float atmoHash31(vec3 p) {
    p = fract(p * 0.1031);
    p += dot(p, p.zyx + 31.32);
    return fract((p.x + p.y) * p.z);
}

vec3 atmoHash33(vec3 p) {
    p = fract(p * vec3(0.1031, 0.1030, 0.0973));
    p += dot(p, p.yxz + 33.33);
    return fract((p.xxy + p.yxx) * p.zyx);
}

float atmoValueNoise3D(vec3 p) {
    vec3 i = floor(p);
    vec3 f = fract(p);
    vec3 u = smoothstep(0.0, 1.0, f);
    float sum = 0.0;
    for (int k = min(frameCounter, 0); k < 8; ++k) {
        vec3 d = vec3(float(k & 1), float((k >> 1) & 1), float(k >> 2));
        vec3 w = mix(1.0 - u, u, d);
        sum += (w.x * w.y * w.z) * atmoHash31(i + d);
    }
    return sum;
}

#ifdef LUMITHOS_OVERWORLD
// A catalogue of point sources on cube faces. Integer grid extents keep
// cell boundaries on the face edges; each face has its own star positions.
vec3 galacticStars(vec2 uv, float face, float frequency, float population, float footprint) {
    vec2 grid = uv * frequency;
    vec3 h = atmoHash33(vec3(floor(grid), face + frequency));
    if (h.z >= population) return vec3(0.0);
    vec3 star = atmoHash33(vec3(floor(grid), face + frequency + 37.0));
    vec2 delta = fract(grid) - (0.24 + 0.52 * h.xy);
    float radius = mix(0.035, 0.10, star.x * star.x);
    float area = radius * radius;
    float width = area + 0.45 * pow(footprint * frequency, 2.0);
    float flux = exp2(-2.0 * dot(delta, delta) / width) * area / width;
    vec3 tint = mix(vec3(0.73, 0.82, 1.0), vec3(1.0, 0.86, 0.70), star.y);
    return tint * flux * mix(0.035, 0.32, star.z * star.z);
}

vec3 evalStarfield(vec3 dir, vec3 sunDir) {
    float starScale = float(STAR_INTENSITY);
    if (starScale <= 0.0) return vec3(0.0);

    // Stars emerge smoothly during nautical/astronomical twilight as sun dips below horizon.
    float localAir = exp(-max(atmoCameraRadius() - ATMO_BOTTOM_R - 1.0, 0.0) / ATMO_H_RAYLEIGH);
    float nightMask = (1.0 - localAir * smoothstep(-0.14, 0.03, sunDir.y)) * (1.0 - localAir * rainStrength);
    if (nightMask <= 1e-3) return vec3(0.0);

    // Rotate star sphere slowly with worldTime so constellations drift naturally across the night sky.
    float rot = float(worldTime) * (TWO_PI / 24000.0);
    float cr = cos(rot), sr = sin(rot);
    vec3 sDir = vec3(dir.x * cr - dir.y * sr, dir.x * sr + dir.y * cr, dir.z);

    vec3 stars = vec3(0.0);
    // Layer 1: bright landmark stars with realistic O/B/A/G/K blackbody color tints.
    vec3 p1 = sDir * 135.0;
    vec3 c1 = floor(p1);
    vec3 h1 = atmoHash33(c1);
    vec3 off1 = fract(p1) - (0.18 + 0.64 * h1);
    float d1 = dot(off1, off1);
    if (h1.x > 0.965) {
        float lum = pow(saturate(1.0 - d1 * 28.0), 4.0) * pow((h1.x - 0.965) / 0.035, 1.5);
        float twinkle = 0.85 + 0.15 * sin(frameTimeCounter * (2.5 + h1.y * 4.0) + h1.z * TWO_PI);
        vec3 tint = mix(vec3(0.68, 0.82, 1.0), vec3(1.0, 0.82, 0.58), h1.y);
        stars += tint * (lum * twinkle * 0.42);
    }

    // Layer 2: denser faint starfield.
    vec3 p2 = sDir * 280.0;
    vec3 c2 = floor(p2);
    vec3 h2 = atmoHash33(c2 + 19.7);
    vec3 off2 = fract(p2) - (0.20 + 0.60 * h2);
    float d2 = dot(off2, off2);
    if (h2.x > 0.955) {
        float lum = pow(saturate(1.0 - d2 * 24.0), 3.5) * ((h2.x - 0.955) / 0.045);
        vec3 tint = mix(vec3(0.75, 0.86, 1.0), vec3(1.0, 0.92, 0.80), h2.z);
        stars += tint * (lum * 0.14);
    }

    // Galactic coordinates on the rotating sky. The old stellar disk extends
    // all the way around; only the centre-facing sector contains the bulge.
    const vec3 pole = normalize(vec3(0.32, 0.24, 0.91));
    const vec3 core = vec3(0.6, -0.8, 0.0);
    float latitude = dot(sDir, pole);
    if (abs(latitude) < 0.45) {
        float towardCore = dot(sDir, core);
        float longitudeSide = dot(sDir, cross(pole, core));
        float bulge = exp2(-8.0 * (1.0 - towardCore) - 52.0 * latitude*latitude);
        float disk = exp2(-21.0 * abs(latitude));
        float edge = 1.0 - smoothstep(0.30, 0.45, abs(latitude));
        vec3 field = sDir * 11.0;
        float broad = 0.0, clouds = 0.0;
        for (int c = min(frameCounter, 0); c < 3; ++c) {
            vec3 cp = c == 0 ? field : (c == 1 ? field * 2.9 + broad : field * 9.1);
            float n = atmoValueNoise3D(cp);
            if (c == 0) broad = n;
            clouds += (c == 0 ? 0.55 : (c == 1 ? 0.30 : 0.15)) * n;
        }
        // Dust occupies patches on the near side of the disk. Break it up
        // along longitude rather than carving a continuous central groove.
        float dustLat = latitude - 0.055*longitudeSide + 0.10*(broad - 0.5);
        float dustCover = exp2(-150.0*dustLat*dustLat) * smoothstep(0.36, 0.65, clouds);
        vec3 transmission = exp(-dustCover * vec3(2.18, 2.25, 2.32));
        float cloudLight = mix(0.42, 1.0, smoothstep(0.25, 0.78, clouds));
        // Silver disk with cool faint outskirts; reserve warm white for the nucleus.
        vec3 coreTint = mix(vec3(0.033, 0.036, 0.040), vec3(0.040, 0.036, 0.033),
                            smoothstep(0.80, 0.98, bulge));
        vec3 distantStars = vec3(0.011, 0.014, 0.020)*disk + coreTint*bulge;
        stars += distantStars * cloudLight * transmission * edge;
        float population = clamp((0.40*disk + 0.9*bulge) * cloudLight * transmission.g * edge, 0.0, 1.0);
        vec3 a = abs(sDir);
        vec3 chart = a.x >= max(a.y, a.z) ? sDir.yzx : (a.y >= a.z ? sDir.zxy : sDir);
        float face = a.x >= max(a.y, a.z) ? 0.0 : (a.y >= a.z ? 2.0 : 4.0);
        face += step(0.0, chart.z);
        vec2 uv = 0.5 * (chart.xy / abs(chart.z) + 1.0);
        float angle = skyPixelAngle();
        float footprint = 0.5 * angle / (chart.z * chart.z);
        for (int g = min(frameCounter, 0); g < 2; ++g) {
            stars += (g == 0 ? 1.0 : 0.48) * galacticStars(uv, face, g == 0 ? 220.0 : 443.0, population, footprint);
        }
    }

    return stars * (nightMask * starScale);
}
#endif

#if !defined(STAGE_ATMO_TRANS_WRITE) && !defined(STAGE_ATMO_MULTI_WRITE) && !defined(STAGE_ATMO_SKY_WRITE)

// begin3 computes the same camera incident light for every receiver.
vec3 getDirectLightColor() {
    #ifdef LUMITHOS_END
        return vec3(1.45, 0.83, 2.10) * endFlashIntensity;
    #elif defined(LUMITHOS_NETHER)
        return vec3(0.0);
    #else
        return lumiFrame.sunlight.rgb;
    #endif
}

// Physical Sky-View LUT evaluation + optional Sun Disc (limb darkening), Textured Moon Disc, and Stars.
#ifdef LUMITHOS_OVERWORLD
vec3 atmoSkyRadiance(vec3 d, vec3 sunDir) {
    vec2 uv = atmoClampTexelUV(atmoDirToSkyUV(d, sunDir), ATMO_SKY_RES);
    return max(textureLod(atmoSkyTex, uv, 0.0).rgb, vec3(0.0));
}
#endif

// Diffuse light and fog sample the sky table without the sun, moon or star field.
vec3 diffuseAtmosphere(vec3 dir) {
    #ifdef LUMITHOS_OVERWORLD
        return atmoSkyRadiance(normalize(dir), getSunDir());
    #else
        return evalDimensionSky(dir, skyPixelAngle(), false);
    #endif
}

// Preserve the diffuse sky along this same ray for cloud in-scattering.
// The celestial discs and stars are visible background, not incident airlight.
vec3 evalSkyAtmosphere(vec3 dir, bool includeDisc, out vec3 airlight) {
    #ifndef LUMITHOS_OVERWORLD
        float footprint = skyPixelAngle();
        airlight = vec3(0.0); // Nubis is an overworld volume.
        return evalDimensionSky(dir, footprint, includeDisc);
    #else
    vec3 d = normalize(dir);
    vec3 sunDir = getSunDir();
    airlight = atmoSkyRadiance(d, sunDir);
    vec3 sky = airlight;

    if (includeDisc) {
        float camR = atmoCameraRadius();
        float muHorizon = atmoHorizonCos(camR);
        float altitudeBlend = smoothstep(1.0, 12.0, camR - ATMO_BOTTOM_R);
        float horizonMask = smoothstep(-0.001, 0.012, d.y - altitudeBlend * muHorizon);
        float clearMask = 1.0 - rainStrength * (1.0 - altitudeBlend);

        if (horizonMask > 1e-4 && clearMask > 1e-4) {
            vec3 viewTrans = sampleAtmoTransmittance(camR, mix(max(d.y, 0.0), d.y, altitudeBlend));

            // 1) Physical Sun Disc with realistic limb darkening + exact atmospheric reddening.
            const float sunCosRadius = 0.99980; // ~1.15 deg angular radius (matches natural sunrise timing)
            float sunCos = dot(d, sunDir);
            if (sunCos > sunCosRadius - 0.00025) {
                float discEdge = smoothstep(sunCosRadius - 0.00012, sunCosRadius + 0.00006, sunCos);
                float r2 = saturate((1.0 - sunCos) / (1.0 - sunCosRadius));
                float limb = 0.45 + 0.55 * sqrt(max(1.0 - r2, 0.0));
                sky += ATMO_SUN_IRRADIANCE * viewTrans * (discEdge * limb * 5.2 * horizonMask * clearMask);
            }

            // 2) Textured Lunar Disc with gentle procedural maria shading.
            vec3 moonDir = -sunDir;
            const float moonCosRadius = 0.99982;
            float moonCos = dot(d, moonDir);
            if (moonCos > moonCosRadius - 0.00025) {
                float discEdge = smoothstep(moonCosRadius - 0.00012, moonCosRadius + 0.00006, moonCos);
                vec3 moonUp = abs(moonDir.y) < 0.99 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
                vec3 mT = normalize(cross(moonUp, moonDir));
                vec3 mB = cross(moonDir, mT);
                vec2 mUV = vec2(dot(d, mT), dot(d, mB)) / sqrt(max(1.0 - moonCosRadius * moonCosRadius, 1e-6));
                float maria = 0.72 + 0.28 * atmoValueNoise3D(vec3(mUV * 3.2, 1.7));
                float limb = 0.65 + 0.35 * sqrt(max(1.0 - dot(mUV, mUV), 0.0));
                sky += vec3(1.25, 1.32, 1.45) * viewTrans * (discEdge * maria * limb * horizonMask * clearMask);
            }

        }
        // A sky miss can see past a floating island or beyond loaded terrain.
        // Keep the galaxy in its true direction through the horizon; only
        // its optical path uses the lower-sky continuation, not the star map.
        vec3 stars = evalStarfield(d, sunDir);
        float skyMu = atmoSkyMu(camR, d.y);
        if (maxOf(stars) > 0.0 && !atmoHitsGround(camR, skyMu))
            sky += stars * sampleAtmoTransmittance(camR, skyMu);
    }

    return sky;
    #endif
}

vec3 evalSkyAtmosphere(vec3 dir, bool includeDisc) {
    vec3 airlight;
    return evalSkyAtmosphere(dir, includeDisc, airlight);
}

#ifdef VOLUMETRIC_CLOUDS

bool cloudDomeIncludesLowerHemisphere() {
    #if CLOUD_MODE == 1
        return nubisFullDome(cameraPosition.y);
    #else
        return false;
    #endif
}

vec2 cloudDomeDirToUV(vec3 d, bool fullSphere) {
    float v = skyElevationUV(d.y, fullSphere);
    return vec2(atan(d.z, d.x) * (0.5 * INV_PI) + 0.5, v);
}

vec3 cloudDomeUVToDir(vec2 uv) {
    float v = cloudDomeIncludesLowerHemisphere() ? uv.y * 2.0 - 1.0 : uv.y;
    float elev = (v * abs(v)) * HALF_PI;
    float phi = (uv.x - 0.5) * TWO_PI;
    float cosE = cos(elev);
    return normalize(vec3(cos(phi) * cosE, sin(elev), sin(phi) * cosE));
}
#endif

#if defined(VOLUMETRIC_CLOUDS) && !defined(STAGE_CLOUD_SKY_WRITE) && !defined(STAGE_CLOUD_NOISE_WRITE)
bool cloudDomeUV(vec3 d, out vec2 uv) {
    bool fullSphere = cloudDomeIncludesLowerHemisphere();
    if (!(fullSphere || d.y > -0.02)) return false;
    uv = cloudDomeDirToUV(d, fullSphere);
    return true;
}

vec4 sampleCloudDome(vec2 uv) {
    const vec2 res = vec2(CLOUD_SKY_RES);
    vec2 cuv = (clamp(uv, vec2(0.0), vec2(1.0)) * (res - 1.0) + 0.5) / res;
    return textureLod(colortex10, cuv, 0.0);
}

vec3 compositeCloudDome(vec3 sky, vec4 cloud) {
    return max(sky * saturate(cloud.a) + max(cloud.rgb, vec3(0.0)), vec3(0.0));
}
#endif

// Sky evaluation with the precomputed cloud reflection dome.
vec3 skyWithCloudDome(vec3 dir, vec3 sky) {
    #if defined(VOLUMETRIC_CLOUDS) && !defined(STAGE_CLOUD_SKY_WRITE) && !defined(STAGE_CLOUD_NOISE_WRITE)
        vec2 uv;
        if (cloudDomeUV(normalize(dir), uv)) sky = compositeCloudDome(sky, sampleCloudDome(uv));
    #endif
    return sky;
}

vec3 diffuseSky(vec3 dir) {
    return skyWithCloudDome(dir, diffuseAtmosphere(dir));
}

vec3 detailedSky(vec3 dir) {
    return skyWithCloudDome(dir, evalSkyAtmosphere(dir, true));
}

// A ray leaving the screen or voxel grid has unknown visibility beyond it.
// Use the lightmap at the reflecting surface, independent of camera and block light.
float reflectionSkyVisibility(float skyLight) {
    #ifdef LUMITHOS_OVERWORLD
        return smoothstep(0.70, 0.98, skyLight);
    #else
        // Other dimensions have their own environment and no Overworld skylight.
        return 1.0;
    #endif
}

// Primary sky pixels have an explicit angular footprint; no ddx/ddy is needed
// in compute passes. Secondary/diffuse callers retain the shared evalSky API.
vec3 evalVisibleSky(vec3 dir, float angularFootprint) {
    #ifdef LUMITHOS_OVERWORLD
        return evalSkyAtmosphere(dir, true);
    #else
        return evalDimensionSky(dir, angularFootprint, true);
    #endif
}

#if defined(AERIAL_PERSPECTIVE) && defined(LUMITHOS_OVERWORLD)
struct AerialPath {
    AtmoSegment medium;
    float midR;
    float rainBlend;
    float dissolve;
    bool rainy;
    bool blendSky;
};

// Both overlays and full fog need the same attenuation. Only full fog samples the sky.
bool sampleAerialPath(vec3 worldPos, float skyLight, out AerialPath path) {
    float dist = length(worldPos);
    if (dist <= 2.0) return false;

    // Keep caves clear while allowing fog over distant shaded cliffs seen from outdoors.
    float eyeSky = smoothedEyeLightmap().y;
    float skyMask = smoothstep(0.02, 0.35, max(skyLight, eyeSky * smoothstep(24.0, 96.0, dist)));
    if (skyMask <= 1e-4) return false;

    float camR = atmoCameraRadius();
    float surfR = atmoRadiusAtWorldHeight(cameraPosition.y + worldPos.y);
    path.midR = 0.5 * (camR + surfR);
    float midAltKm = max(path.midR - ATMO_BOTTOM_R, 0.0);
    float nearRamp = smoothstep(4.0, 40.0, dist);
    float opticalKm = dist * (0.0055 * float(FOG_DENSITY)) * nearRamp * skyMask;
    path.medium = atmoSegment(midAltKm, opticalKm);

    #ifdef LOD_MOD_ACTIVE
        float maxViewDist = max(lodFarPlane(), 64.0);
    #else
        float maxViewDist = max(far, 64.0);
    #endif
    float dissolveT = smoothstep(maxViewDist * 0.58, maxViewDist * 0.96, dist) * skyMask;
    path.dissolve = dissolveT * dissolveT * (0.5 + 0.5 * dissolveT);
    path.rainy = rainStrength > 1e-3;
    path.blendSky = path.rainy || path.dissolve > 1e-4;
    path.rainBlend = 0.0;
    if (path.rainy) {
        path.rainBlend = (1.0 - exp(-opticalKm * (0.20 * rainStrength))) * 0.72;
    }
    return true;
}

vec3 finishAerialPath(AerialPath path, vec3 horizonSky, inout vec3 physInscatter) {
    vec3 trans = path.medium.transmittance;
    if (path.blendSky) {
        if (path.rainy) {
            trans *= (1.0 - path.rainBlend);
            physInscatter = physInscatter * (1.0 - path.rainBlend) + horizonSky * path.rainBlend;
        }
        trans *= (1.0 - path.dissolve);
        physInscatter = physInscatter * (1.0 - path.dissolve) + horizonSky * path.dissolve;
    }
    return saturate(trans);
}
#endif

// Transmittance-only counterpart of evalAerialPerspective for callers that attenuate
// additive specular contributions without needing atmospheric in-scattering.
vec3 evalAerialTransmittance(vec3 worldPos, vec3 rayDir, float skyLight) {
    #ifndef AERIAL_PERSPECTIVE
        return vec3(1.0);
    #elif !defined(LUMITHOS_OVERWORLD)
        vec3 trans, inscatter;
        evalDimensionFog(worldPos, rayDir, trans, inscatter);
        return trans;
    #else
        AerialPath path;
        if (!sampleAerialPath(worldPos, skyLight, path)) return vec3(1.0);
        vec3 unused = vec3(0.0);
        return finishAerialPath(path, vec3(0.0), unused);
    #endif
}

// Physical aerial perspective and smooth horizon dissolve.
// Integrates finite-path Rayleigh + Mie + Ozone single & multiple scattering directly
// from the same atmospheric medium as the Sky-View LUT (avoiding double-Rayleigh color
// distortion), then smoothly dissolves chunk edges into the live sky horizon.
void evalAerialPerspective(vec3 worldPos, vec3 rayDir, float skyLight,
                           out vec3 outTransmittance, out vec3 outInscatter) {
    #ifndef AERIAL_PERSPECTIVE
        outTransmittance = vec3(1.0);
        outInscatter = vec3(0.0);
        return;
    #elif !defined(LUMITHOS_OVERWORLD)
        evalDimensionFog(worldPos, rayDir, outTransmittance, outInscatter);
        return;
    #else
    AerialPath path;
    if (!sampleAerialPath(worldPos, skyLight, path)) {
        outTransmittance = vec3(1.0);
        outInscatter = vec3(0.0);
        return;
    }

    vec3 d = normalize(rayDir);
    vec3 sunDir = getSunDir();
    vec3 moonDir = -sunDir;

    float midR = path.midR;
    AtmoSegment segment = path.medium;
    vec3 integ = atmoSegmentIntegral(segment);

    float muHoriz = atmoHorizonCos(midR);
    float rainDirect = 1.0 - 0.72 * rainStrength;
    float sunAbove = smoothstep(muHoriz - 0.015, muHoriz + 0.015, sunDir.y) * rainDirect;
    float moonAbove = smoothstep(muHoriz - 0.015, muHoriz + 0.015, moonDir.y) * rainDirect;

    vec3 inScatter = atmoLightScatter(segment, atmoLightPhase(d, sunDir), midR, sunDir.y,
                                      max(sunDir.y, muHoriz), sunAbove) * ATMO_SUN_IRRADIANCE;
    inScatter += atmoLightScatter(segment, atmoLightPhase(d, moonDir), midR, moonDir.y,
                                  max(moonDir.y, muHoriz), moonAbove) * ATMO_MOON_IRRADIANCE;

    vec3 physInscatter = max(inScatter * integ, vec3(0.0));

    vec3 horizonSky = vec3(0.0);
    if (path.blendSky) {
        vec3 fogDir = normalize(vec3(d.x, max(d.y, 0.0), d.z));
        horizonSky = diffuseAtmosphere(fogDir);
    }
    outTransmittance = finishAerialPath(path, horizonSky, physInscatter);
    outInscatter = max(physInscatter, vec3(0.0));
    #endif
}

#endif

#endif
