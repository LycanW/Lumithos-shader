#ifndef LUMI_ENTITY_PATCH_GLSL
#define LUMI_ENTITY_PATCH_GLSL

// The scene references immutable draw-time texels directly. Admission
// controls the working set visible to trace consumers, not the backing
// address. Rejected patches cannot publish a pose or a held-light moment.
#if defined(STAGE_ENTITY_CAPTURE) || defined(SELECT_SCENE_SOURCES) || defined(STAGE_ENTITY_PUBLISH)
#include "/lib/scene/HeldLightMoments.glsl"
#endif

const uint PATCH_WORDS = 8u;
const uint PATCH_HAND_FIELD = 3u;
const uint ENTITY_CAPTURE_TEXELS = 5u * ENTITY_TEXEL_CAPACITY;
const uint ENTITY_CAPTURE_BASE = ENTITY_TEXEL_BASE;
const uint ENTITY_META_BASE = ENTITY_CAPTURE_BASE + ENTITY_CAPTURE_TEXELS;
const uint ENTITY_PATCH_END = ENTITY_META_BASE + PATCH_WORDS * MAX_ENTITY_PRIMITIVES;

#define PATCH_WORD(i, j)         entityPool.words[ENTITY_META_BASE + PATCH_WORDS * (i) + (j)]
#define PATCH_DIMENSIONS(i)      PATCH_WORD(i, 0u)
#define PATCH_FINGERPRINT(i)     PATCH_WORD(i, 1u)
#define PATCH_CAPTURE_WORD(i)    PATCH_WORD(i, 2u)
#define PATCH_HAND_WORD(i)       PATCH_WORD(i, PATCH_HAND_FIELD)
#define PATCH_MOMENT_WORD(i, k)  PATCH_WORD(i, 4u + (k))
#define PATCH_CAPTURE_TEXEL(i)   entityPool.words[ENTITY_CAPTURE_BASE + (i)]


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
    PATCH_FINGERPRINT(src) = 0u;
    PATCH_CAPTURE_WORD(src) = offset;
    PATCH_HAND_WORD(src) = 0u;
}

void capturePatchTexel(uint address, vec4 rgba, inout uint fingerprint) {
    uint texel = packUnorm4x8(rgba);
    PATCH_CAPTURE_TEXEL(address) = texel;
    fingerprint = (fingerprint ^ texel) * 16777619u;
}

void finishEntityPatch(uint src, uint fingerprint) {
    PATCH_FINGERPRINT(src) = fingerprint;
}

void setPatchLight(uint src, ivec4 fixedMoment) {
    bool mainTorch = heldItemId == HELD_TORCH_ID;
    bool paired = mainTorch && heldItemId2 == HELD_TORCH_ID;
    if (paired && fixedMoment.w > 0) {
        PATCH_HAND_WORD(src) = linkTorchPatch(src);
    } else {
        PATCH_HAND_WORD(src) = mainTorch ? 1u : 2u;
    }
    for (uint k = 0u; k < 4u; ++k) PATCH_MOMENT_WORD(src, k) = uint(fixedMoment[k]);
}
#elif defined(SELECT_SCENE_SOURCES)
vec3 torchPatchCenter(uint src) {
    ivec4 m;
    for (uint k = 0u; k < 4u; ++k) m[k] = int(PATCH_MOMENT_WORD(src, k));
    return vec3(m.xyz) / float(m.w);
}

// Atomic capture order must not decide between equal projected positions.
bool torchBefore(vec3 a, vec3 b) {
    if (a.x != b.x) return a.x < b.x;
    if (a.z != b.z) return a.z < b.z;
    return a.y < b.y;
}

// The camera can turn independently of the arms. Both flames may be on
// the same side of the view. Separate their emitting geometry in 3D, then
// recover the ordinary hand tags before sorting or publishing any patch.
void resolvePairedTorches() {
    uint first = takeTorchPatches();
    if (first == 0u) return;
    vec3 left = torchPatchCenter(first - 1u);
    vec3 right = left;
    for (uint id = PATCH_HAND_WORD(first - 1u); id != 0u; id = PATCH_HAND_WORD(id - 1u)) {
        vec3 p = torchPatchCenter(id - 1u);
        if (torchBefore(p, left)) left = p;
        if (torchBefore(right, p)) right = p;
    }
    vec3 midpoint = 0.5 * (left + right);
    for (uint id = first; id != 0u; ) {
        uint src = id - 1u;
        id = PATCH_HAND_WORD(src);
        vec3 offset = torchPatchCenter(src) - midpoint;
        PATCH_HAND_WORD(src) = dot(offset, right - left) < 0.0 ? 2u : 1u;
    }
}

int compareEntityPatches(uint a, uint b) {
    uint x = PATCH_DIMENSIONS(a), y = PATCH_DIMENSIONS(b);
    if (x != y) return x < y ? -1 : 1;
    for (uint k = PATCH_HAND_FIELD; k < PATCH_WORDS; ++k) {
        x = PATCH_WORD(a,k); y = PATCH_WORD(b,k);
        if (x != y) return x < y ? -1 : 1;
        if (k == PATCH_HAND_FIELD && x == 0u) break;
    }
    // Distinguish equal geometry with different materials cheaply. A tie
    // still compares the complete patch; a hash is never its identity.
    x = PATCH_FINGERPRINT(a); y = PATCH_FINGERPRINT(b);
    if (x != y) return x < y ? -1 : 1;
    uint p = PATCH_CAPTURE_WORD(a), q = PATCH_CAPTURE_WORD(b);
    uint n = entityPatchArea(a);
    for (uint k = 0u; k < n; ++k) {
        x = PATCH_CAPTURE_TEXEL(p+k); y = PATCH_CAPTURE_TEXEL(q+k);
        if (x != y) return x < y ? -1 : 1;
    }
    return 0;
}
#elif defined(STAGE_ENTITY_PUBLISH)

void publishEntityPatch(uint src) {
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
    uint offset = PATCH_CAPTURE_WORD(texturePatch);
    return unpackUnorm4x8(PATCH_CAPTURE_TEXEL(offset + uint(texel.x + texel.y * size.x)));
}
#endif

#undef PATCH_WORD
#undef PATCH_DIMENSIONS
#undef PATCH_FINGERPRINT
#undef PATCH_CAPTURE_WORD
#undef PATCH_HAND_WORD
#undef PATCH_MOMENT_WORD
#undef PATCH_CAPTURE_TEXEL

#endif
