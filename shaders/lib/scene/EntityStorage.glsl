#ifndef LUMI_ENTITY_STORAGE_GLSL
#define LUMI_ENTITY_STORAGE_GLSL

// Iris discovers boolean shader options through #ifdef and #ifndef.
#ifdef ENTITY_REFLECTIONS
#ifdef SPECULAR_REFLECTIONS
#define ENTITY_REFLECTIONS_ENABLED
const int HELD_TORCH_ID = 20100;
const int LOCAL_PLAYER_ENTITY_ID = 30101;
const float HELD_LIGHT_MOMENT_SCALE = 1048576.0;
const uint MAX_ENTITY_PRIMITIVES = 16384u;
const uint ENTITY_TEXEL_CAPACITY = 1048576u;
const uint ENTITY_BRICK_WORDS = (VOXEL_BRICK_COUNT + 31) / 32;
#ifdef TAA_ENABLED
    #define ENTITY_REFLECTION_HISTORY
    const uint ENTITY_POSE_BITS = 22u;
    const uint ENTITY_POSE_WORDS = 1u << (ENTITY_POSE_BITS - 5u);
#endif

layout(std430, binding = 5) REFLECTION_GEOMETRY_ACCESS buffer EntityPoolBuffer {
    ivec4 heldLightMoments[2]; // View-space first moment and emitting weight, in fixed point.
    uint texelCount;
    uint words[];
} entityPool;

const uint ENTITY_OCCUPIED_BASE = TOTAL_VOXELS;
const uint ENTITY_BRICK_BASE = ENTITY_OCCUPIED_BASE + MAX_ENTITY_PRIMITIVES;
const uint ENTITY_TEXEL_BASE = ENTITY_BRICK_BASE + ENTITY_BRICK_WORDS;

#include "/lib/scene/EntityPatch.glsl"

// Each region is an lvalue so capture can use SSBO atomics at the same address as tracing.
#define ENTITY_HEAD(i)          entityPool.words[(i)]
#define ENTITY_OCCUPIED_SLOT(i) entityPool.words[ENTITY_OCCUPIED_BASE + (i)]
#define ENTITY_BRICK_BITS(i)    entityPool.words[ENTITY_BRICK_BASE + (i)]
#ifdef ENTITY_REFLECTION_HISTORY
    const uint ENTITY_POSE_BASE = ENTITY_PATCH_END;
    #define ENTITY_POSE_BITS_AT(i) entityPool.words[ENTITY_POSE_BASE + (i)]
#endif

#ifdef ENTITY_REFLECTION_HISTORY
    uint entityPoseWord(uint pose, int frame) {
        return uint(frame & 1) * ENTITY_POSE_WORDS + (pose >> 5u);
    }
#endif
#endif
#endif

#endif
