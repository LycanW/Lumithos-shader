#ifndef LIB_REPROJECTION_GLSL
#define LIB_REPROJECTION_GLSL

#include "/lib/Resources.glsl"

#ifdef ENTITY_REFLECTION_HISTORY
uniform sampler2D glossHistoryTex;

bool reflectionPoseChanged(ivec2 trackingPixel, int otherFrame) {
    vec3 tracking = texelFetch(glossHistoryTex, trackingPixel, 0).xyz;
    if (tracking.z >= 0.0) return false;
    uint pose = uint(tracking.x) | (uint(tracking.y) << 11u);
    uint bits = ENTITY_POSE_BITS_AT(entityPoseWord(pose, otherFrame));
    return (bits & (1u << (pose & 31u))) == 0u;
}
#endif

// Reproject current camera-relative world position to previous unjittered screen UV.
vec2 reprojectWorldToPrevUV(vec3 worldPos) {
    vec3 prevWorld = worldPos + cameraVelocity;
    vec4 prevClip = gbufferPreviousProjection * (gbufferPreviousModelView * vec4(prevWorld, 1.0));
    if (prevClip.w <= 0.0) return vec2(-1.0);
    return (prevClip.xy / prevClip.w) * 0.5 + 0.5;
}

// Jitter-compensated screen-space reprojection:
// Computes exact unjittered motion (prevUnjitUV - currUnjitUV) so static pixels
// stay locked to currUV with zero subpixel jitter or drift.
vec2 reprojectScreenUV(vec2 currUV, vec3 worldPos) {
    vec2 prevUnjitUV = reprojectWorldToPrevUV(worldPos);
    if (prevUnjitUV.x < 0.0) return vec2(-1.0);
    vec4 currClip = gbufferProjection * (gbufferModelView * vec4(worldPos, 1.0));
    if (currClip.w <= 0.0) return vec2(-1.0);
    vec2 currUnjitUV = (currClip.xy / currClip.w) * 0.5 + 0.5;
    return currUV + (prevUnjitUV - currUnjitUV);
}

#endif
