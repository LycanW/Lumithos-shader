#ifndef LIB_VOXEL_FACE_GLSL
#define LIB_VOXEL_FACE_GLSL

// Dominant axis ties prefer X, then Y. Cache and geometry use different zero signs.
uint voxelFaceIndex(vec3 n, bool positiveZero) {
    vec3 a = abs(n);
    bvec3 positive = positiveZero ? greaterThanEqual(n, vec3(0.0)) : greaterThan(n, vec3(0.0));
    uint y = positive.y ? 2u : 3u;
    uint z = positive.z ? 4u : 5u;
    uint yz = a.y >= a.z ? y : z;
    return a.x >= max(a.y, a.z) ? (positive.x ? 0u : 1u) : yz;
}

vec3 faceIndexToNormal(uint faceIdx) {
    vec3 n = vec3((faceIdx & 1u) == 0u ? 1.0 : -1.0);
    return mix(vec3(0.0), n, equal(uvec3(faceIdx >> 1u), uvec3(0u, 1u, 2u)));
}

// Both sampling frames use Y as tangent on X faces. On +/-Y the guide
// points its bitangent along +/-Z, the cache uses the opposite handedness.
void voxelSamplingAxes(uint face, bool cacheFrame, out vec3 T, out vec3 B) {
    T = face < 2u ? vec3(0, 1, 0) : vec3(face == 5u ? -1 : 1, 0, 0);
    bool negate = ((face & 1u) != 0u) != (cacheFrame && (face >> 1u) == 1u);
    B = face >= 4u ? vec3(0, 1, 0) : vec3(0, 0, negate ? -1 : 1);
}

// Canonical 6-face indexing:
// 0: +X, 1: -X, 2: +Y, 3: -Y, 4: +Z, 5: -Z
uint normalToFaceIndex(vec3 n) {
    return voxelFaceIndex(n, false);
}

// Pack Track 1 face descriptor (32 bits):
// [8:0]   tileX (0..511)
// [17:9]  tileY (0..511)
// [21:18] sizeExp (log2 tile pixels, 15 selects an extension)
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
// Exponent 15 is an escape. A literal 32768-pixel face uses this path too.
// Preserve valid, tint, translucency and emission in the ordinary positions.
bool extendedFace(uint desc) { return ((desc >> 18u) & 15u) == 15u; }
uint faceRecord(uint desc) { return desc & 0x3ffffu; }
uint mappedFaceDesc(uint record, uint flags) {
    return (flags & 0xfe000000u) | (15u << 18u) | record;
}

// The packed index holds the 15-bit lattice coordinate on either side
// of the texel boundary. A subtexel is relative to the actual atlas.
vec2 terrainInset(vec2 invAtlas) { return invAtlas * (1.0 / 256.0); }

vec2 unpackTerrainUV(uint word) {
    uvec2 q = uvec2(word & 65535u, word >> 16u);
    vec2 delta = terrainInset(1.0 / vec2(max(textureSize(lumiBlockAtlas, 0), ivec2(1))));
    return vec2((q + 1u) >> 1u) / 32768.0 + mix(delta, -delta, bvec2(q & 1u));
}

uint faceEmissionLevel(uint desc) { return (desc >> FACE_EMISSION_SHIFT) & 15u; }
bool faceIsTinted(uint desc) { return ((desc >> FACE_TINTED_BIT) & 1u) != 0u; }
bool faceIsTranslucent(uint desc) { return ((desc >> FACE_TRANSLUCENT_BIT) & 1u) != 0u; }

void decodeFaceMaterial(uint desc, out bool isTinted, out bool isTranslucent, out float emissive) {
    isTinted        = faceIsTinted(desc);
    isTranslucent   = faceIsTranslucent(desc);
    emissive        = float(faceEmissionLevel(desc)) * (1.0 / 15.0);
}

#endif
