#ifndef LUMI_HALF_GLSL
#define LUMI_HALF_GLSL

// ---- Half4x16 Helpers ----
uvec2 packHalf4x16(vec4 v) {
    return uvec2(packHalf2x16(v.xy), packHalf2x16(v.zw));
}

vec4 unpackHalf4x16(uvec2 v) {
    return vec4(unpackHalf2x16(v.x), unpackHalf2x16(v.y));
}

// ---- Explicit Round-to-Nearest-Even FP16 ----
vec4 roundHalf(vec4 v) {
    uvec4 b = floatBitsToUint(v);
    vec4 r = uintBitsToFloat((b + uvec4(0x00000fffu) + ((b >> 13u) & uvec4(1u))) & uvec4(0xffffe000u));
    r = mix(r, roundEven(v * 16777216.0) * 0.000000059604644775390625, lessThan(abs(v), vec4(0.00006103515625)));
    return mix(r, v, greaterThanEqual(b & uvec4(0x7fffffffu), uvec4(0x7f800000u)));
}

#endif
