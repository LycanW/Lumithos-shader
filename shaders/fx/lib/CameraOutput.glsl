#ifndef LIB_CAMERA_OUTPUT_GLSL
#define LIB_CAMERA_OUTPUT_GLSL

#include "/lib/camera/HdrLayout.glsl"

#include "/lib/core/Bilinear.glsl"
#include "/fx/lib/Bloom.glsl"
#include "/fx/lib/Camera.glsl"
#include "/fx/lib/CameraWhiteBalance.glsl"
#include "/fx/lib/Tonemap.glsl"

const uint CAMERA_VIEWFINDER_BINS = 64u;
const int CAMERA_VIEWFINDER_HISTOGRAM_ROW = 1;

vec3 sampleCameraHdr(sampler2D sceneTex, ivec2 px, ivec2 res) {
    vec3 hdr = max(texelFetch(sceneTex, px + cameraHdrTileOffset(res), 0).rgb, vec3(0.0));
    return any(isnan(hdr)) || any(isinf(hdr)) ? vec3(0.0) : hdr;
}

vec3 sampleBloomBilinear(sampler2D bloomTex, ivec2 px, ivec2 res) {
    BloomRect u0 = getBloomRect(0, true, res);
    vec2 uv = (vec2(px) + 0.5) / vec2(res);
    vec2 pos = uv * vec2(u0.size) - 0.5;
    ivec2 base = ivec2(floor(pos));
    vec2 f = pos - vec2(base);
    vec4 t00, t10, t01, t11;
    fetchBilinearCorners(bloomTex, base, u0.origin, u0.size, t00, t10, t01, t11);
    vec3 c00 = max(t00.rgb, vec3(0.0));
    vec3 c10 = max(t10.rgb, vec3(0.0));
    vec3 c01 = max(t01.rgb, vec3(0.0));
    vec3 c11 = max(t11.rgb, vec3(0.0));
    return mix(mix(c00, c10, f.x), mix(c01, c11, f.x), f.y);
}

vec3 cameraDisplayColor(vec3 hdr, sampler2D bloomTex, ivec2 px, ivec2 res, float exposure, vec3 whiteBalanceScale,
                        vec3 transmission, vec3 foreground) {
    #ifdef BLOOM_ENABLED
        hdr = mix(hdr, sampleBloomBilinear(bloomTex, px, res), float(BLOOM_STRENGTH));
    #endif
    hdr = hdr * transmission + foreground;
    return linearToSrgb(applyTonemap(applyCameraWhiteBalance(hdr, whiteBalanceScale) * exposure));
}

vec3 cameraDisplayColor(vec3 hdr, sampler2D bloomTex, ivec2 px, ivec2 res, float exposure, vec3 whiteBalanceScale) {
    return cameraDisplayColor(hdr, bloomTex, px, res, exposure, whiteBalanceScale, vec3(1.0), vec3(0.0));
}

#endif
