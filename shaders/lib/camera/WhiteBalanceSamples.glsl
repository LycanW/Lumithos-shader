#ifndef LUMI_WHITE_BALANCE_SAMPLES_GLSL
#define LUMI_WHITE_BALANCE_SAMPLES_GLSL

#include "/lib/core/Color.glsl"
#include "/lib/surface/GBuffer.glsl"
#include "/lib/surface/LabPBR.glsl"
#include "/lib/camera/CameraWhiteBalance.glsl"

const uint WHITE_BALANCE_SAMPLE_COUNT = gl_WorkGroupSize.x * gl_WorkGroupSize.y;
shared vec4 whiteBalanceSamples[WHITE_BALANCE_SAMPLE_COUNT];

vec4 whiteBalanceSample(ivec2 px, ivec2 currOff) {
    ivec2 gpx = clamp(ivec2((vec2(px) + 0.5) * renderScaleRatio()), ivec2(0), renderRes() - 1);
    float depth = texelFetch(depthtex1, gpx, 0).r;
    if (depth >= 0.999999 || texelFetch(depthtex0, gpx, 0).r < depth - 1e-7) return vec4(0.0);

    GBufferMat material = readGBuffer(gpx);
    if (material.isHand || material.emission > 0.0 || isLabPBRMetal(material.f0) || material.roughness < 0.50) {
        return vec4(0.0);
    }
    float neutral = smoothstep(0.72, 0.91, minOf(material.albedo) / max(maxOf(material.albedo), 1e-5));
    if (neutral == 0.0 || luma(material.albedo) < 0.035) return vec4(0.0);

    vec3 hdr = max(texelFetch(taaHistTex, px + currOff, 0).rgb, vec3(0.0));
    if (any(isnan(hdr)) || any(isinf(hdr))) return vec4(0.0);
    float brightnessWeight = smoothstep(0.002, 0.04, luma(hdr));
    if (brightnessWeight == 0.0) return vec4(0.0);

    // Divide out known surface color and reject highly saturated light sources.
    vec3 light = hdr / material.albedo;
    float saturationWeight = smoothstep(0.08, 0.30, minOf(light) / maxOf(light));
    float weight = neutral * brightnessWeight * saturationWeight;
    return vec4(light * (weight / luma(light)), weight);
}

vec4 adaptWhiteBalance(vec4 evidence, vec4 previous) {
    vec3 target = vec3(1.0);
    if (evidence.w > 4.0) {
        vec3 illuminant = evidence.rgb / evidence.w;
        vec3 gains = clamp(CAMERA_D65_CONE / (CAMERA_RGB_TO_CONE * illuminant), vec3(0.5), vec3(2.0));
        target = mix(target, gains, smoothstep(4.0, 16.0, evidence.w));
    }

    vec3 prior = frameCounter > 2 && previous.w > 0.0 ? previous.rgb : vec3(1.0);
    // A one-second time constant also smooths the return to neutral.
    float blend = 1.0 - exp(-clamp(frameTime, 0.0, 0.1));
    return vec4(mix(prior, target, blend), 1.0);
}

#endif
