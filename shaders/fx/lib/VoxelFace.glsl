#ifndef LIB_VOXEL_FACE_GLSL
#define LIB_VOXEL_FACE_GLSL

// Dominant axis ties prefer X, then Y. Cache and geometry use different zero signs.
uint voxelFaceIndex(vec3 n, bool positiveZero) {
    vec3 a = abs(n);
    bvec3 positive = positiveZero ? greaterThanEqual(n, vec3(0.0)) : greaterThan(n, vec3(0.0));
    if (a.x >= a.y && a.x >= a.z) return positive.x ? 0u : 1u;
    if (a.y >= a.z)               return positive.y ? 2u : 3u;
    return positive.z ? 4u : 5u;
}

// Canonical 6-face indexing:
// 0: +X, 1: -X, 2: +Y, 3: -Y, 4: +Z, 5: -Z
uint normalToFaceIndex(vec3 n) {
    return voxelFaceIndex(n, false);
}

// Pack Track 1 face descriptor (32 bits):
// [8:0]   tileX (0..511)
// [17:9]  tileY (0..511)
// [21:18] sizeExp (log2 tile pixels, 0..15)
// [24:22] uvTransform (swapUV<<2 | flipU<<1 | flipV)
// [25]    isTinted
// [26]    isTranslucent
// [30:27] emissiveLevel (0..15)
// [31]    valid (1)
const uint FACE_EMISSION_SHIFT = 27u;
const uint FACE_TINTED_BIT = 25u;
const uint FACE_TRANSLUCENT_BIT = 26u;

uint packFaceDesc(uvec2 tileCoord, uint sizeExp, uint uvTransform, bool isTinted, bool isTranslucent, uint emissiveLevel) {
    return (tileCoord.x & 511u)
         | ((tileCoord.y & 511u) << 9u)
         | ((sizeExp & 15u) << 18u)
         | ((uvTransform & 7u) << 22u)
         | (uint(isTinted) << FACE_TINTED_BIT)
         | (uint(isTranslucent) << FACE_TRANSLUCENT_BIT)
         | ((emissiveLevel & 15u) << FACE_EMISSION_SHIFT)
         | 0x80000000u;
}

uvec2 faceTile(uint desc) { return uvec2(desc & 511u, (desc >> 9u) & 511u); }
uint faceSizePixels(uint desc) { return 1u << ((desc >> 18u) & 15u); }
uint faceUVTransform(uint desc) { return (desc >> 22u) & 7u; }
uint faceEmissionLevel(uint desc) { return (desc >> FACE_EMISSION_SHIFT) & 15u; }
bool faceIsTinted(uint desc) { return ((desc >> FACE_TINTED_BIT) & 1u) != 0u; }
bool faceIsTranslucent(uint desc) { return ((desc >> FACE_TRANSLUCENT_BIT) & 1u) != 0u; }

void decodeFaceMaterial(uint desc, out bool isTinted, out bool isTranslucent, out float emissive) {
    isTinted        = faceIsTinted(desc);
    isTranslucent   = faceIsTranslucent(desc);
    emissive        = float(faceEmissionLevel(desc)) * (1.0 / 15.0);
}

#endif
