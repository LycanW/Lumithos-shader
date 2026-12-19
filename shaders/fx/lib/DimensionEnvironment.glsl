#ifndef LIB_DIMENSION_ENVIRONMENT_GLSL
#define LIB_DIMENSION_ENVIRONMENT_GLSL

// Alternate environments use scene-linear radiance and no screen derivatives:
// the same functions are called by primary shading, voxel rays and cache updates.
// Adapted from the author's sound-factory deep-space.slang.
#ifdef LUMITHOS_END
uint endSkyHash(ivec2 cell) {
    uint h = uint(cell.x) * 0x9e3779b1u + uint(cell.y) * 0x85ebca77u;
    h ^= h >> 16;
    h *= 0x7feb352du;
    h ^= h >> 15;
    return h;
}

float endSkyNoise(vec3 p) {
    ivec3 cell = ivec3(floor(p));
    const ivec2 slice = ivec2(37, 113);
    ivec2 c = cell.xy + cell.z * slice;
    vec3 f = fract(p);
    f = f*f*(3. - 2.*f);
    float a = mix(float(endSkyHash(c) >> 8), float(endSkyHash(c + ivec2(1,0)) >> 8), f.x);
    float b = mix(float(endSkyHash(c + ivec2(0,1)) >> 8), float(endSkyHash(c + ivec2(1,1)) >> 8), f.x);
    c += slice;
    float d = mix(float(endSkyHash(c) >> 8), float(endSkyHash(c + ivec2(1,0)) >> 8), f.x);
    float e = mix(float(endSkyHash(c + ivec2(0,1)) >> 8), float(endSkyHash(c + ivec2(1,1)) >> 8), f.x);
    return mix(mix(a, b, f.y), mix(d, e, f.y), f.z) / 16777216.;
}

float endSkyCloud(vec3 p) {
    float sum = 0., amplitude = .52;
    for (int i = min(frameCounter, 0); i < 5; ++i) {
        sum += amplitude * endSkyNoise(p);
        p = 2.07*p.yzx + vec3(7.3, 19.1, 3.7);
        amplitude *= .5;
    }
    return sum;
}

// A star's energy is spread over its pixel footprint when it becomes smaller
// than a pixel. Even the brightest points stay put while the camera moves.
vec3 endSkyStars(vec2 p, float population, float size, float pixel) {
    uint h = endSkyHash(ivec2(floor(p)));
    vec2 center = .19 + .62 * vec2(h & 255u, (h >> 8) & 255u) / 255.;
    float magnitude = float((h >> 16) & 255u) / 255.;
    float visible = float(h >> 24) < population * 256. ? 1. : 0.;
    vec2 delta = fract(p) - center;
    float d2 = dot(delta, delta);
    float radius = size * (.40 + .60*magnitude*magnitude);
    float r2 = radius*radius, width = r2 + .48*pixel*pixel;
    float core = exp2(-2.*d2/width) * r2/width;
    float haloWidth = 8.*r2 + .48*pixel*pixel;
    float halo = .045 * smoothstep(.77, 1., magnitude) * exp2(-2.*d2/haloWidth) * 8.*r2/haloWidth;
    vec3 tint = mix(vec3(.52,.71,1.), vec3(1.,.82,.65), float(h & 63u)/63.);
    return tint * (core + halo) * (.16 + .84*magnitude*magnitude) * visible
         * (1. - smoothstep(.18, .46, pixel));
}

vec3 endStarPopulation(vec2 sky, float pixel, float spine, float knots) {
    vec3 stars = vec3(0.);
    for (int i = min(frameCounter, 0); i < 3; ++i) {
        float freq = i == 0 ? 219. : (i == 1 ? 497. : 77.7);
        vec2 shift = i == 1 ? vec2(36.) : vec2(0.);
        float pop  = i == 0 ? (.052 + .45*spine) : (i == 1 ? (.62*spine*knots) : .16);
        float sz   = i == 0 ? .088 : (i == 1 ? .105 : .075);
        float w    = i == 1 ? .61 : 1.;
        stars += endSkyStars(sky*freq + shift, pop, sz, pixel*freq) * w;
    }
    return stars;
}

const vec3 endBandNormal = normalize(vec3(.64, -.78, 1.));

float endRiftCoordinate(vec3 ray, out vec3 folded, out float latitude, out float cloud, out float lace) {
    // One continuous celestial density field. Galaxy, emitting knots and dark
    // dust occupy the same regions rather than three independent sky patterns.
    float bend = endSkyNoise(ray*4. + 5.) - .5;
    folded = ray + .08*bend*vec3(.3, 1., -.6);
    cloud = endSkyCloud(folded*19.);
    lace = endSkyNoise(folded*105. + 5.*cloud) - .5;
    latitude = dot(ray, endBandNormal) + .18*bend;
    return latitude + .016 + .085*(cloud - .5) + .04*bend + .018*lace;
}

// Choose the visual hotspot on the band independently of terrain lighting.
vec3 endBurstCenter() {
    vec3 horizon = normalize(cross(endBandNormal, vec3(0., 1., 0.)));
    vec3 ascending = cross(endBandNormal, horizon);
    ascending *= sign(ascending.y);
    vec3 eventDir = mat3(gbufferModelViewInverse) * (endFlashPosition * .01);
    if (dot(eventDir, horizon) < 0.) horizon = -horizon;
    float angle = mix(.50, .82, clamp(.5 + .5*dot(eventDir, ascending), 0., 1.));
    return cos(angle)*horizon + sin(angle)*ascending;
}

const float endBurstHalfArc = .58; // radians along the band, fading to zero at either tip


vec3 evalEndEnvironment(vec3 direction, float angularFootprint, bool detailed) {
    vec3 ray = normalize(direction);
    vec3 folded;
    float latitude, cloud, lace;
    float rift = endRiftCoordinate(ray, folded, latitude, cloud, lace);
    float halo = exp2(-24.*latitude*latitude);
    float spine = exp2(-178.*latitude*latitude);
    float dust = 1. - .92*exp2(-1900.*rift*rift);
    float knots = smoothstep(.27, .78, cloud + .14*lace);
    float warm = smoothstep(.46, .79, endSkyNoise(folded*7. + 12.));
    vec3 pearl = mix(vec3(.018,.009,.048), vec3(.048,.017,.036), warm);
    vec3 space = vec3(.00064,.00038,.0012);
    space += halo * (.22 + .78*knots*dust) * vec3(.004,.002,.010);
    space += spine * dust * (.10 + 1.35*knots*knots) * pearl;
    float pocket = smoothstep(.46, .74, endSkyNoise(folded*4. - 8.) + .52*(cloud - .5));
    float rim = exp2(-19.*abs(cloud + .08*lace - .55));
    vec3 gasColor = mix(vec3(.005,.014,.028), vec3(.032,.008,.034),
                           smoothstep(.24, .72, endSkyNoise(folded*3. + 21.)));
    space += halo * dust * pocket * (.05 + .62*rim) * gasColor;
    if (detailed && endFlashIntensity > 0.) {
        // The vanilla event supplies both the envelope and the sky direction
        // (view-space vector of length 100). Light the existing dust fissure.
        float seam = (1. - dust) * (.28 + .72*knots);
        float hotCore = exp2(-15000.*rift*rift) * (.25 + .75*knots);
        vec3 rupture = vec3(.32,.085,.64)*seam + vec3(.95,.68,1.08)*hotCore;
        // Sky appearance only. Diffuse sky samples retain the quiet background.
        float alignment = dot(ray, endBurstCenter());
        float seamWeight = mix(.18, 1., smoothstep(-1., 1., alignment));
        float hotspot = smoothstep(cos(endBurstHalfArc), 1., alignment);
        // Accent the core relative to the surrounding fissure so bloom does
        // not turn this whole section into an opaque white streak.
        vec3 coreAccent = vec3(.95,.68,1.08) * hotCore * hotspot;
        space += endFlashIntensity * (rupture * seamWeight + coreAccent);
    }
    if (!detailed) return space;

    // Charts place individual point stars only; no nebula is projected or blended.
    float blend = smoothstep(.35, .65, ray.y);
    vec3 stars = vec3(0.);
    for (int c = min(frameCounter, 0); c < 2; ++c) {
        float cw = c == 0 ? (1. - blend) : blend;
        if (cw > 0.) {
            float scale = 1. / (c == 0 ? (1. - ray.y) : (1. + ray.y));
            vec2 chart = c == 0 ? (ray.xz * scale) : (ray.zx * scale + 23.);
            stars += cw * endStarPopulation(chart, angularFootprint * scale, spine, knots);
        }
    }
    return space + .42 * stars * dust * float(STAR_INTENSITY);
}
#endif

#ifndef LUMITHOS_OVERWORLD
vec3 evalDimensionSky(vec3 direction, float angularFootprint, bool detailed) {
    #ifdef LUMITHOS_NETHER
        // This is a distant environmental boundary, not an unoccluded ambient
        // term added to every surface. Enclosed rooms still rely on local light.
        float horizon = exp2(-3.0 * direction.y * direction.y);
        return mix(vec3(0.018, 0.004, 0.002), vec3(0.065, 0.014, 0.006), horizon);
    #else
        return evalEndEnvironment(direction, angularFootprint, detailed);
    #endif
}

void evalDimensionFog(vec3 worldPos, vec3 direction, out vec3 transmittance, out vec3 inscatter) {
    float distanceToSurface = length(worldPos);
    #ifdef LUMITHOS_NETHER
        vec3 extinction = vec3(0.010, 0.016, 0.022);
    #else
        vec3 extinction = vec3(0.0014, 0.0017, 0.0011);
    #endif
    transmittance = exp(-extinction * max(distanceToSurface - 8.0, 0.0) * float(FOG_DENSITY));
    #ifdef LUMITHOS_END
        // In-scattering is light integrated over the surroundings. Sampling
        // the celestial map along the view ray paints the hidden sky on solids.
        vec3 fogRadiance = vec3(0.003, 0.0035, 0.006);
    #else
        vec3 fogRadiance = evalDimensionSky(normalize(direction), 0.0, false);
    #endif
    inscatter = fogRadiance * (1.0 - transmittance);
}
#endif

#endif
