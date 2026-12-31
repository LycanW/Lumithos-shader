#ifndef LUMI_ENTITY_PATCH_GLSL
#define LUMI_ENTITY_PATCH_GLSL

// A patch owns two addresses. Capture never moves. Admission may repack only
// the published range. Ordering compares the content, independent of either address.
const uint PATCH_WORDS = 8u;
const uint PATCH_HAND_FIELD = 3u;
const uint ENTITY_CAPTURE_TEXELS = 2u * ENTITY_TEXEL_CAPACITY;
const uint ENTITY_CAPTURE_BASE = ENTITY_TEXEL_BASE + ENTITY_TEXEL_CAPACITY;
const uint ENTITY_META_BASE = ENTITY_CAPTURE_BASE + ENTITY_CAPTURE_TEXELS;
const uint ENTITY_PATCH_END = ENTITY_META_BASE + PATCH_WORDS * MAX_ENTITY_PRIMITIVES;

#define PATCH_WORD(i, j)         entityPool.words[ENTITY_META_BASE + PATCH_WORDS * (i) + (j)]
#define PATCH_DIMENSIONS(i)      PATCH_WORD(i, 0u)
#define PATCH_PUBLISHED_WORD(i)  PATCH_WORD(i, 1u)
#define PATCH_CAPTURE_WORD(i)    PATCH_WORD(i, 2u)
#define PATCH_HAND_WORD(i)       PATCH_WORD(i, PATCH_HAND_FIELD)
#define PATCH_MOMENT_WORD(i, k)  PATCH_WORD(i, 4u + (k))
#define PATCH_CAPTURE_TEXEL(i)   entityPool.words[ENTITY_CAPTURE_BASE + (i)]
#define PATCH_SCENE_TEXEL(i)     entityPool.words[ENTITY_TEXEL_BASE + (i)]

uvec2 entityPatchSize(uint src) {
    uint dims = PATCH_DIMENSIONS(src);
    return uvec2(dims & 65535u, dims >> 16u);
}

uint entityPatchArea(uint src) {
    uvec2 size = entityPatchSize(src);
    return size.x * size.y;
}

#if defined(STAGE_ENTITY_CAPTURE)
void beginEntityPatch(uint src, ivec2 size, uint offset) {
    PATCH_DIMENSIONS(src) = uint(size.x) | (uint(size.y) << 16u);
    PATCH_PUBLISHED_WORD(src) = offset;
    PATCH_CAPTURE_WORD(src) = offset;
    PATCH_HAND_WORD(src) = 0u;
}

void capturePatchTexel(uint address, vec4 rgba) {
    PATCH_CAPTURE_TEXEL(address) = packUnorm4x8(rgba);
}

void setPatchLight(uint src, int hand, ivec4 fixedMoment) {
    PATCH_HAND_WORD(src) = uint(hand + 1);
    for (uint k = 0u; k < 4u; ++k) PATCH_MOMENT_WORD(src, k) = uint(fixedMoment[k]);
}
#elif defined(SELECT_SCENE_SOURCES)
void assignPatchRange(uint src, uint offset) {
    PATCH_PUBLISHED_WORD(src) = offset;
}

int compareEntityPatches(uint a, uint b) {
    uint x = PATCH_DIMENSIONS(a), y = PATCH_DIMENSIONS(b);
    if (x != y) return x < y ? -1 : 1;
    for (uint k = PATCH_HAND_FIELD; k < PATCH_WORDS; ++k) {
        x = PATCH_WORD(a,k); y = PATCH_WORD(b,k);
        if (x != y) return x < y ? -1 : 1;
        if (k == PATCH_HAND_FIELD && x == 0u) break;
    }
    uint p = PATCH_CAPTURE_WORD(a), q = PATCH_CAPTURE_WORD(b);
    uint n = entityPatchArea(a);
    for (uint k = 0u; k < n; ++k) {
        x = PATCH_CAPTURE_TEXEL(p+k); y = PATCH_CAPTURE_TEXEL(q+k);
        if (x != y) return x < y ? -1 : 1;
    }
    return 0;
}
#elif defined(STAGE_ENTITY_PUBLISH)
#include "/lib/scene/HeldLightMoments.glsl"

void publishEntityPatch(uint src) {
    uint first = PATCH_CAPTURE_WORD(src);
    uint offset = PATCH_PUBLISHED_WORD(src);
    uint count = entityPatchArea(src);
    for (uint i = 0u; i < count; ++i)
        PATCH_SCENE_TEXEL(offset + i) = PATCH_CAPTURE_TEXEL(first + i);
    uint hand = PATCH_HAND_WORD(src);
    if (hand != 0u) {
        for (uint i = 0u; i < 4u; ++i)
            accumulateHeldLightMoment(hand - 1u, i, int(PATCH_MOMENT_WORD(src, i)));
    }
}
#else
vec4 sampleEntityPatch(uint texturePatch, vec2 uv) {
    ivec2 size = ivec2(entityPatchSize(texturePatch));
    ivec2 texel = clamp(ivec2(uv * vec2(size)), ivec2(0), size - 1);
    uint offset = PATCH_PUBLISHED_WORD(texturePatch);
    return unpackUnorm4x8(PATCH_SCENE_TEXEL(offset + uint(texel.x + texel.y * size.x)));
}
#endif

#undef PATCH_WORD
#undef PATCH_DIMENSIONS
#undef PATCH_PUBLISHED_WORD
#undef PATCH_CAPTURE_WORD
#undef PATCH_HAND_WORD
#undef PATCH_MOMENT_WORD
#undef PATCH_CAPTURE_TEXEL
#undef PATCH_SCENE_TEXEL

#endif
