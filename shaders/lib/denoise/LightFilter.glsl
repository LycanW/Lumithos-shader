#ifndef LIB_LIGHT_FILTER_GLSL
#define LIB_LIGHT_FILTER_GLSL

#include "/lib/frame/Projection.glsl"

#include "/lib/sampling/DiffuseSampling.glsl"
#include "/lib/sampling/SpecularSampling.glsl"
#include "/lib/history/SurfaceGuide.glsl"

uniform sampler2D lightGuideTex;
uniform sampler2D diffuseWorkTex;
uniform sampler2D diffuseHistoryTex;
#ifdef SPECULAR_REFLECTIONS
uniform sampler2D glossWorkTex;
uniform sampler2D glossHistoryTex;
#endif

#if defined(DIFFUSE_PATH_TRACING) && DIFFUSE_MODE == 2 && defined(SPECULAR_REFLECTIONS) && !defined(SPECULAR_CHECKERBOARD) && SPECULAR_LOBE_MODE == 0
    #define DENSE_LIGHT_INPUT
#endif

struct FilterSurface {
    vec3 face, normal;
    float rough, z;
};

bool inFrame(ivec2 p) {
    return all(greaterThanEqual(p, ivec2(0))) && all(lessThan(p, ivec2(screenSize())));
}

vec3 filterViewPosition(ivec2 p) {
    return screenToView(vec3((vec2(p) + 0.5) * texelSize(), texelFetch(depthtex1, p, 0).r));
}

FilterSurface decodeFilterSurface(vec4 guide) {
    return FilterSurface(filterNormal(guide.x), filterNormal(guide.y), guide.z, guide.w);
}

FilterSurface filterSurface(ivec2 p) {
    return decodeFilterSurface(texelFetch(lightGuideTex, p, 0));
}

// Four full-resolution tiles: slow/intermediate, fast, prepared sample, spatial result.
ivec2 workPixel(ivec2 p, int tile) {
    return p + ivec2(tile & 1, tile >> 1) * ivec2(screenSize());
}

// Dot the difference between the two perspective view positions with the receiver plane normal.
struct FilterPlane { float incidence; vec2 pixelSlope; };
FilterPlane filterPlane(ivec2 p, vec3 face) {
    vec2 ndc = (vec2(p) + 0.5) * (2.0 * texelSize()) - 1.0;
    #ifdef TAA_ENABLED
        ndc -= currentTaaJitterNdc();
    #endif
    vec3 n = mat3(gbufferModelView) * face;
    vec2 slope = n.xy / vec2(gbufferProjection[0][0], gbufferProjection[1][1]);
    return FilterPlane(dot(ndc + gbufferProjection[2].xy, slope) - n.z, 2.0 * slope * texelSize());
}

bool sameFilterPlane(float depth, vec3 receiverFace, vec3 sampleFace) {
    return !(depth <= 0.0 || dot(receiverFace, sampleFace) < 0.90);
}

float weightOnFilterPlane(FilterSurface a, FilterSurface b, FilterPlane plane, ivec2 delta) {
    float gap = (b.z - a.z) * plane.incidence + b.z * dot(vec2(delta), plane.pixelSlope);
    float dz = max(0.008, a.z * texelSize().y * 2.0);
    float cosine = max(dot(a.normal, b.normal), 0.0);
    float cos2 = cosine * cosine;
    float cos4 = cos2 * cos2;
    return exp(-abs(gap) / dz) * (cos4 * cos4);
}

float surfaceWeight(FilterSurface a, FilterSurface b, FilterPlane plane, ivec2 delta) {
    if (!sameFilterPlane(b.z,a.face,b.face)) return 0.0;
    return weightOnFilterPlane(a,b,plane,delta);
}

float glossWeight(float a, float b, float cosine) {
    if (a < 0.0 || b < 0.0) return 0.0;
    float width = max(a*a, 0.01);
    return exp(-abs(a-b) / width - max(1.0-cosine, 0.0) / (width*width));
}

float filterTapWeight(FilterSurface a, FilterSurface b, FilterPlane plane, ivec2 delta, bool glossy) {
    float weight = surfaceWeight(a, b, plane, delta);
    if (glossy) weight *= glossWeight(a.rough, b.rough, dot(a.normal, b.normal));
    return weight;
}

// Fraction of the optical path beyond the reflector, bounded even for sky hits.
float reflectionFraction(float distance, float eyeDistance) {
    if (distance >= 65504.0) return 1.0;
    return distance / max(distance + eyeDistance, 1e-5);
}

float nextHistoryAge(float previousAge, float coverage, float maxAge) {
    return clamp((previousAge + 1.0) * sqrt(clamp(coverage, 0.0, 1.0)), 1.0, maxAge);
}

// Both temporal clipping and spatial variance use the same observation
// boundary. A young estimate cannot supply a stable variance on its own.
bool youngHistory(float age) { return age<=4.0; }

float signalVariance(float mean, float secondMoment) {
    return max(secondMoment - mean * mean, 0.0);
}

float dominantFraction(float roughness, float cosine) {
    float headOn = 0.298475 * log(39.4115 - 39.0029 * roughness);
    return clamp(mix(headOn, 1.0, pow(1.0 - clamp(cosine,0.0,1.0), 10.8649)), 0.0, 1.0);
}

// The virtual image of a reflector has axial magnification 1 / (1 + 2*k*d).
float virtualImageDistance(float hit, float curvature, float incidence, float eyeDist, float noV, float dominant) {
    float inverseScale = 1.0 + 2.0 * curvature * incidence * hit;
    if (abs(inverseScale) < 1e-5) inverseScale = inverseScale < 0.0 ? -1e-5 : 1e-5;
    float silhouette = 1.0 + eyeDist * (1.0 - noV) * max(curvature,0.0);
    return dominant * hit / (inverseScale * silhouette);
}

vec3 clampResponsive(vec3 slow, vec3 fast, vec3 mean, vec3 sigma) {
    vec3 lo = min(fast, mean - 2.0*sigma), hi = max(fast, mean + 2.0*sigma);
    return clamp(slow, lo, hi);
}

float resetFraction(float slowLuma, float localLuma, float spatialSigma, float noiseSigma) {
    float band = 4.5 * spatialSigma + 2.0 * noiseSigma;
    return 0.5 * max(abs(slowLuma-localLuma)-band, 0.0) / (max(slowLuma, localLuma) + band + 1e-6);
}

#endif
