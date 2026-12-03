#version 430 compatibility

/*
    const int colortex0Format = RGBA16F;
    const int colortex1Format = RG32UI;
    const int colortex2Format = R32UI;
    const int colortex3Format = RGBA16F;
    const int colortex4Format = RGBA16F;
    const int colortex5Format = RGBA16F;

    const bool colortex0Clear = true;
    const bool colortex1Clear = false;
    const bool colortex2Clear = false;
    const bool colortex3Clear = false;
    const bool colortex4Clear = false;
    const bool colortex5Clear = false;
*/

#include "/lib/CameraOutput.glsl"
#if defined(CAMERA_VIEWFINDER) && DEBUG_VIEW == 0
    #include "/lib/CameraViewfinder.glsl"
#endif

uniform sampler2D taaHistTex;
uniform sampler2D scratchTex;
uniform sampler2D exposureTex;
uniform sampler2D colortex9;
uniform sampler2D colortex13;

in vec2 vUV;
layout(location = 0) out vec4 fragColor;

vec4 sampleRenderBilinear(sampler2D tex, vec2 renderPos, ivec2 rRes) {
    vec2 pos = renderPos - 0.5;
    ivec2 base = ivec2(floor(pos));
    vec2 f = pos - vec2(base);
    ivec2 maxP = rRes - 1;
    vec4 c00 = texelFetch(tex, clamp(base + ivec2(0, 0), ivec2(0), maxP), 0);
    vec4 c10 = texelFetch(tex, clamp(base + ivec2(1, 0), ivec2(0), maxP), 0);
    vec4 c01 = texelFetch(tex, clamp(base + ivec2(0, 1), ivec2(0), maxP), 0);
    vec4 c11 = texelFetch(tex, clamp(base + ivec2(1, 1), ivec2(0), maxP), 0);
    return mix(mix(c00, c10, f.x), mix(c01, c11, f.x), f.y);
}

void main() {
    ivec2 res = displayRes();
    ivec2 px = clamp(ivec2(gl_FragCoord.xy), ivec2(0), res - 1);
    vec3 hdr = sampleCameraHdr(taaHistTex, px, res);

    #if DEBUG_VIEW == 5 || DEBUG_VIEW == 6
        vec3 display = linearToSrgb(hdr);
    #elif DEBUG_VIEW != 0
        vec3 display = linearToSrgb(applyTonemap(hdr * float(EXPOSURE)));
    #else
        vec4 hand;
        vec3 handTransmission;
        if (renderScaleFactor < 1.0) {
            ivec2 rRes = renderRes();
            vec2 rPos = (vec2(px) + 0.5) * renderScaleRatio();
            hand = sampleRenderBilinear(colortex9, rPos, rRes);
            handTransmission = hand.a > 0.0 ? sampleRenderBilinear(colortex13, rPos, rRes).rgb : vec3(1.0);
        } else {
            hand = texelFetch(colortex9, px, 0);
            handTransmission = hand.a > 0.0 ? texelFetch(colortex13, px, 0).rgb : vec3(1.0);
        }
        vec3 display = cameraDisplayColor(hdr, scratchTex, px, res,
                                         cameraExposure(exposureTex), cameraWhiteBalanceScale(exposureTex),
                                         handTransmission, hand.rgb);
        #ifdef CAMERA_VIEWFINDER
            display = drawCameraViewfinder(display, vec2(px) + 0.5, res, exposureTex);
        #endif
    #endif

    fragColor = vec4(display, 1.0);
}
