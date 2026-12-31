#ifndef LUMI_BLUE_NOISE_GLSL
#define LUMI_BLUE_NOISE_GLSL

#include "/lib/core/Math.glsl"

// Heitz (2019). A 16x16 Bayer rank selects the 2D Sobol sample.
// Temporal rotation advances by one frame at a time.
uint bayer256(ivec2 p) {
    uint x = uint(p.x) & 15u;
    uint y = uint(p.y) & 15u;
    uint z = x ^ y;
    uint r = ((z & 1u) << 7u) | ((y & 1u) << 6u)
           | ((z & 2u) << 4u) | ((y & 2u) << 3u)
           | ((z & 4u) << 1u) | ((y & 4u) << 0u)
           | ((z & 8u) >> 2u) | ((y & 8u) >> 3u);
    return r;
}

// Apply the eight Sobol direction numbers to a bit-reversed byte. The
// Bayer rank already has this bit order in the screen-space sampler.
uint sobolFromRank(uint rank) {
    rank ^= (rank & 0x0fu) << 4u;
    rank ^= (rank & 0x33u) << 2u;
    return rank ^ ((rank & 0x55u) << 1u);
}

uint sobolDim1_8(uint k) {
    return sobolFromRank(bitfieldReverse(k) >> 24u);
}

uniform sampler2D ggxBlueNoise;

vec2 sampleBlueNoiseRG(ivec2 samplePx, int sampleIndex) {
    // R2 translates the 128x128 tile between antithetic sample pairs.
    uvec2 phase = (uint(sampleIndex) >> 1u) * uvec2(3242174889u, 2447445414u);
    ivec2 cell = (samplePx + ivec2(phase >> 25u)) & 127;
    vec2 xi = (texelFetch(ggxBlueNoise, cell, 0).rg * 255.0 + 0.5) / 256.0;
    if ((sampleIndex & 1) != 0) xi = vec2(1.0 - xi.x, fract(xi.y + 0.5));
    return xi;
}

vec2 stbn2D(ivec2 px, int frame, uint salt) {
    // Rotate pixel grid lightly by salt so independent dimensions never correlate.
    ivec2 sp = px + ivec2(int((salt * 5u) & 15u), int((salt * 11u) & 15u));
    uint idx = bayer256(sp);
    vec2 bn  = (vec2(idx, sobolFromRank(idx)) + 0.5) * (1.0 / 256.0);
    // Stride-1 R2 temporal sequence + salt phase shift (constant across screen -> preserves spatial blue noise!)
    float t  = float(frame & 2047) + float(salt) * 17.0;
    return fract(bn + vec2(0.7548776662, 0.5698402909) * t);
}

// 4x4x4 Bayer-Sobol ranks. Each bit plane must distinguish all eight octants.
// The parity bit alternates across faces. The other two bits recover x and z via XOR with parity.
uint bayer3D64(ivec3 c) {
    uint x = uint(c.x) & 3u;
    uint y = uint(c.y) & 3u;
    uint z = uint(c.z) & 3u;
    uint xy = x ^ y;
    uint yz = y ^ z;
    uint xyz = xy ^ z;
    return ((xyz & 1u) << 5u) | ((xy & 1u) << 4u) | ((yz & 1u) << 3u)
         | (((xyz >> 1u) & 1u) << 2u) | (((xy >> 1u) & 1u) << 1u) | ((yz >> 1u) & 1u);
}

vec3 stbn3D(ivec3 cell, uint seq, uint salt) {
    ivec3 sc = cell + ivec3(int(salt & 3u), int((salt * 3u) & 3u), int((salt * 5u) & 3u));
    uint idx = bayer3D64(sc);
    uint k   = bitfieldReverse(idx) >> 26u;
    uint sy  = 0u;
    if ((k &  1u) != 0u) sy ^= 0x20u;
    if ((k &  2u) != 0u) sy ^= 0x30u;
    if ((k &  4u) != 0u) sy ^= 0x28u;
    if ((k &  8u) != 0u) sy ^= 0x3Cu;
    if ((k & 16u) != 0u) sy ^= 0x22u;
    if ((k & 32u) != 0u) sy ^= 0x33u;
    uint sz  = 0u;
    if ((k &  1u) != 0u) sz ^= 0x20u;
    if ((k &  2u) != 0u) sz ^= 0x10u;
    if ((k &  4u) != 0u) sz ^= 0x38u;
    if ((k &  8u) != 0u) sz ^= 0x24u;
    if ((k & 16u) != 0u) sz ^= 0x12u;
    if ((k & 32u) != 0u) sz ^= 0x29u;
    vec3 bn  = (vec3(float(idx), float(sy), float(sz)) + 0.5) * (1.0 / 64.0);
    float t  = float(seq & 2047u) + float(salt) * 13.0;
    return fract(bn + vec3(0.8191725134, 0.6710436067, 0.5497004779) * t);
}

#endif
