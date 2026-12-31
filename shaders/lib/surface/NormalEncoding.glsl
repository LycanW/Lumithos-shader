#ifndef LUMI_NORMAL_ENCODING_GLSL
#define LUMI_NORMAL_ENCODING_GLSL

// ---- Octahedral Normal Encoding ----
vec2 lumiOctEncode(vec3 n) {
    n /= (abs(n.x) + abs(n.y) + abs(n.z) + 1e-8);
    if (n.z < 0.0) {
        vec2 s = vec2(n.x >= 0.0 ? 1.0 : -1.0, n.y >= 0.0 ? 1.0 : -1.0);
        n.xy = (1.0 - abs(n.yx)) * s;
    }
    return n.xy * 0.5 + 0.5;
}

vec3 lumiOctDecode(vec2 e) {
    vec2 f = e * 2.0 - 1.0;
    vec3 n = vec3(f.x, f.y, 1.0 - abs(f.x) - abs(f.y));
    if (n.z < 0.0) {
        vec2 s = vec2(n.x >= 0.0 ? 1.0 : -1.0, n.y >= 0.0 ? 1.0 : -1.0);
        n.xy = (1.0 - abs(n.yx)) * s;
    }
    return normalize(n);
}

// Use EVEN quantization scale 254.0 (0..254) so exact center 0.5 maps to integer 127.0 instead of 127.5!
// With odd 255.0, all 6 axis-aligned Minecraft faces (±X, ±Y, ±Z) land dead-center on the 127.5 rounding
// cliff, causing ±1e-7 camera-matrix float noise to snap flat mirror normals by ±0.45° (±10px mirror jump!).
uint lumiPackNormal16(vec3 n) {
    uvec2 q = uvec2(round(clamp(lumiOctEncode(n), 0.0, 1.0) * 254.0));
    return q.x | (q.y << 8u);
}

vec3 lumiUnpackNormal16(uint word) {
    return lumiOctDecode(vec2(word & 255u, (word >> 8u) & 255u) * (1.0 / 254.0));
}

#endif
