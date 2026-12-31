#ifndef LUMI_REFLECTION_POSE_GLSL
#define LUMI_REFLECTION_POSE_GLSL

#ifdef ENTITY_REFLECTION_HISTORY
const uint ENTITY_POSE_BITS = 22u;
const uint ENTITY_POSE_WORDS = 1u << (ENTITY_POSE_BITS - 5u);
#define ENTITY_POSE_BITS_AT(i) entityPool.words[ENTITY_PATCH_END + (i)]

uint entityPoseWord(uint pose, int frame) {
    return uint(frame & 1) * ENTITY_POSE_WORDS + (pose >> 5u);
}

#if defined(STAGE_ENTITY_CAPTURE)
uint entityTrianglePose(vec3 p0, vec3 p1, vec3 p2) {
    // Quantize the three vertices in world space. The integer camera offset
    // keeps the signature stable when the camera-relative voxel grid moves.
    uvec3 offset = uvec3(cameraPositionInt) * 1024u;
    uvec3 a = uvec3(ivec3(round(p0 * 1024.0))) + offset;
    uvec3 b = uvec3(ivec3(round(p1 * 1024.0))) + offset;
    uvec3 c = uvec3(ivec3(round(p2 * 1024.0))) + offset;
    uvec3 h = (a * 0x9e3779b1u) ^ (b * 0x85ebca6bu) ^ (c * 0xc2b2ae35u);
    uint pose = h.x ^ (h.y * 0x27d4eb2du) ^ (h.z * 0x165667b1u);
    pose = (pose ^ (pose >> 16u)) * 0x7feb352du;
    return max((pose ^ (pose >> 15u)) & ((1u << ENTITY_POSE_BITS) - 1u), 1u);
}
#elif defined(STAGE_ENTITY_PUBLISH)
void publishReflectionPose(uint pose, int frame) {
    atomicOr(ENTITY_POSE_BITS_AT(entityPoseWord(pose, frame)), 1u << (pose & 31u));
}
#elif defined(STAGE_POSE_RESET)
void initializeReflectionPoses(uint slot) {
    if (slot < 2u * ENTITY_POSE_WORDS) ENTITY_POSE_BITS_AT(slot) = 0u;
}
void clearFramePoses(uint slot, int frame) {
    if (slot < ENTITY_POSE_WORDS) ENTITY_POSE_BITS_AT(entityPoseWord(0u, frame) + slot) = 0u;
}
#else
#include "/lib/history/LightLayout.glsl"

// All 11-bit integers are exactly representable in the FP16 work image.
const uint POSE_DIGIT_BITS = ENTITY_POSE_BITS / 2u;
const uint POSE_DIGIT_MASK = (1u << POSE_DIGIT_BITS) - 1u;

vec4 encodeReflectionPose(uint pose) {
    return vec4(vec2(uvec2(pose & POSE_DIGIT_MASK, pose >> POSE_DIGIT_BITS)), 0.0, 0.0);
}

vec4 trackReflectionPose(sampler2D work, ivec2 pixel) {
    vec2 digits = texelFetch(work, glossHitPixel(pixel), 0).xy;
    float marker = any(notEqual(digits, vec2(0.0))) ? -1.0 : 0.0;
    return vec4(digits, marker, 0.0);
}

bool reflectionPoseChanged(sampler2D historyTex, ivec2 pixel, int frame) {
    vec3 tracking = texelFetch(historyTex, glossTrackingPixel(pixel, frame), 0).xyz;
    if (tracking.z >= 0.0) return false;
    uint pose = uint(tracking.x) | (uint(tracking.y) << POSE_DIGIT_BITS);
    uint bits = ENTITY_POSE_BITS_AT(entityPoseWord(pose, frame - 1));
    return (bits & (1u << (pose & 31u))) == 0u;
}
#endif
#undef ENTITY_POSE_BITS_AT
#endif

#endif
