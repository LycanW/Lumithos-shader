#ifndef LIB_EMITTER_TEXTURE_SAMPLING_GLSL
#define LIB_EMITTER_TEXTURE_SAMPLING_GLSL
#include "/lib/lighting/EmitterAtlas.glsl"

// A measured surface is either uniform, a rectangular grid of coverage
// words, or the inscribed support of a sub-grid texel. A small, continuous
// uniform component covers every point, including unsampled slivers.
// There is one draw; a visited dark point is never retried.
const float EMITTER_UNIFORM_SHARE = 1.0 / 64.0;

vec2 foldEmitterPoint(vec2 st, bool triangular) {
    return triangular && st.x + st.y > 1.0 ? 1.0 - st : st;
}

uint maskBitRank(uint word, uint rank) {
    uint bit = 0u;
    for (uint stride = 16u; stride != 0u; stride >>= 1u) {
        uint count = uint(bitCount(word & ((1u << stride) - 1u)));
        if (rank >= count) {
            word >>= stride;
            rank -= count;
            bit += stride;
        }
    }
    return bit;
}

uvec2 emitterDimensions(uint size) { return uvec2(size & 65535u,size >> 16u); }

uint emitterBin(uvec2 dims, vec2 st) {
    uvec2 xy = uvec2(clamp(st * vec2(dims),vec2(0),vec2(dims - 1u)));
    return xy.x + dims.x * xy.y;
}

bool emitterBit(uint pdf, uint bin) {
    return (MASK_PAIR(pdf + 1u + (bin >> 5u)).x & (1u << (bin & 31u))) != 0u;
}

// Relative to uniform area on the actual primitive, including the
// two-to-one fold from the square to a triangle. Both consumers use this.
float emitterInverseDensity(uint pdf, vec2 st, bool triangular) {
    if (pdf == 0u) return 1.0;
    uvec2 h = MASK_PAIR(pdf);
    float p;
    if (h.x == 0u) {
        vec2 a = uintBitsToFloat(MASK_PAIR(pdf+1u));
        vec2 b = uintBitsToFloat(MASK_PAIR(pdf+2u));
        p = all(greaterThanEqual(st,a)) && all(lessThan(st,b))
            ? (triangular ? 0.5 : 1.0) / ((b.x-a.x)*(b.y-a.y)) : 0.0;
    } else {
        uvec2 size = emitterDimensions(h.x);
        float count = float(emitterBit(pdf,emitterBin(size,st)));
        if (triangular) count = 0.5 * (count + float(emitterBit(pdf,emitterBin(size,1.0-st))));
        p = count * float(size.x*size.y) / float(h.y);
    }
    return 1.0 / mix(p,1.0,EMITTER_UNIFORM_SHARE);
}

vec2 drawEmitterST(uint pdf, bool triangular, vec2 u, out float inverseDensity) {
    u = clamp(u,vec2(0),vec2(0.99999994));
    inverseDensity = 1.0;
    if (pdf == 0u) return foldEmitterPoint(u, triangular);
    vec2 st;
    if (u.x < EMITTER_UNIFORM_SHARE) {
        u.x /= EMITTER_UNIFORM_SHARE;
        st = foldEmitterPoint(u,triangular);
    } else {
        u.x = (u.x-EMITTER_UNIFORM_SHARE)/(1.0-EMITTER_UNIFORM_SHARE);
        uvec2 h = MASK_PAIR(pdf);
        if (h.x == 0u) {
            st = mix(uintBitsToFloat(MASK_PAIR(pdf+1u)),uintBitsToFloat(MASK_PAIR(pdf+2u)),u);
        } else {
            uvec2 size = emitterDimensions(h.x);
            float draw = u.x * float(h.y);
            uint rank = min(uint(draw),h.y-1u);
            uint lo = 0u, hi = (size.x*size.y-1u) >> 5u;
            while (lo < hi) {
                uint mid = (lo+hi) >> 1u;
                if (rank < MASK_PAIR(pdf+1u+mid).y) hi = mid;
                else lo = mid+1u;
            }
            uvec2 record = MASK_PAIR(pdf+1u+lo);
            uint before = record.y - uint(bitCount(record.x));
            uint bin = 32u*lo + maskBitRank(record.x,rank-before);
            st = (vec2(bin%size.x,bin/size.x) + vec2(fract(draw),u.y)) / vec2(size);
            st = foldEmitterPoint(st,triangular);
        }
    }
    inverseDensity = emitterInverseDensity(pdf,st,triangular);
    return st;
}
#endif
