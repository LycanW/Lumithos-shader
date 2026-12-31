#ifndef LIB_CUTOUT_BOUNDS_GLSL
#define LIB_CUTOUT_BOUNDS_GLSL

// The table is rebuilt from this frame's captured terrain. A collision may
// decline an optimization; only a match on the entire key can change bounds.
uint spriteSlot(uint key) {
    return (key * 2654435769u) >> 21u;
}

// The low 20 bits address a 16x16 region in an atlas up to 16384^2.
// The other three bits map atlas axes to the two sides of the parallelogram.
uint cutoutKey(uvec4 material, vec2 size) {
    if ((material.w >> 28u) != 0u) return 0u; // Water, glass and entity flags.
    vec2 a = unpackTerrainUV(material.x) * size;
    vec2 b = unpackTerrainUV(material.y) * size;
    vec2 c = unpackTerrainUV(material.z) * size;
    vec2 tile = round(min(a, c) * (1.0 / 16.0));
    vec2 lo = tile * 16.0;
    // Leave an extra texel around the footprint at both LODs.
    if (any(lessThan(lo, vec2(2.0))) || any(greaterThan(lo + 18.0, size))) return 0u;
    bvec2 flip = greaterThan(a, c);
    vec2 first = lo + vec2(flip) * 16.0;
    vec2 last = lo + vec2(not(flip)) * 16.0;
    bool alongX = abs(b.x - a.x) > abs(b.y - a.y);
    vec2 middle = alongX ? vec2(last.x, first.y) : vec2(first.x, last.y);
    // The reversed half of a quad extrapolates UVs to a + c - b.
    vec2 err = max(max(abs(a - first), abs(c - last)), abs(b - middle));
    err = max(err, abs((a - first) + (c - last) - (b - middle)));
    if (max(err.x, err.y) > 0.13) return 0u;
    return uint(tile.x) | (uint(tile.y) << 10u) | (uint(flip.x) << 20u)
         | (uint(flip.y) << 21u) | (uint(alongX) << 22u);
}

// The trace still uses the original vertices, separately rounded quad
// anchors, and material UVs. Only the broad phase sees these clipped edges.
bool clipCutoutBounds(uint word, inout vec3 p0, inout vec3 e1, inout vec3 e2) {
    if ((word & 127u) != 127u) return false;
    uint descriptor = word >> 7u;
    uvec2 entry = spriteBounds[spriteSlot(descriptor)];
    if (entry.x != descriptor || entry.y == 0u) return false;
    vec4 margin = unpackUnorm4x8(entry.y);
    vec3 side = e2 - e1;
    p0 += e1 * margin.x + side * margin.y;
    e1 *= 1.0 - margin.x - margin.z;
    e2 = e1 + side * (1.0 - margin.y - margin.w);
    return true;
}

#endif
