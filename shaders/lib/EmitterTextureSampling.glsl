#ifndef LIB_EMITTER_TEXTURE_SAMPLING_GLSL
#define LIB_EMITTER_TEXTURE_SAMPLING_GLSL

#include "/lib/EmitterAtlas.glsl"

float emitterMaterialMass(ivec2 lo, ivec2 hi, float prior) {
    return luma(vec3(emitterAtlasRect(lo, hi).rgb))
         + prior * float((hi.x - lo.x) * (hi.y - lo.y));
}

// Warp a uniform surface point into a luminous part of the selected face.
// Return 1 / PDF relative to uniform unit-face area, including the dark
// fallback prior, so the direct-light estimator remains unbiased.
vec2 sampleMaterialFace(uint desc, vec2 random, out float inversePdf) {
    ivec2 size = emitterAtlas.atlasLayout.xy;
    ivec2 cell = emitterAtlas.atlasLayout.zw;
    ivec2 lo, hi;
    cubeEmitterBounds(desc, size, lo, hi);
    ivec2 span = hi - lo;
    ivec2 a = lo, b = hi;
    inversePdf = 1.0;
    if (any(lessThanEqual(span, ivec2(0)))) return random;

    if (all(equal(lo % cell, ivec2(0))) && all(equal(hi % cell, ivec2(0)))) {
        ivec2 start = lo / cell, end = hi / cell, dims = end - start;
        float sum = emitterMaterialMass(start, end, 0.0);
        if (sum <= 0.0) return random;
        // Full support for an emitting texel that has changed since the
        // integral was built (and for quantization of weak emitters).
        float prior = sum / (32.0 * float(dims.x * dims.y));
        float total = emitterMaterialMass(start, end, prior), root = total;
        for (int axis = 0; axis < 2; ++axis) {
            while (end[axis] - start[axis] > 1) {
                ivec2 mid = end;
                mid[axis] = (end[axis] + start[axis]) / 2;
                float left = emitterMaterialMass(start, mid, prior);
                float draw = random[axis] * total;
                if (draw < left) { end = mid; total = left; }
                else { start[axis] = mid[axis]; draw -= left; total -= left; }
                random[axis] = clamp(draw / total, 0.0, 0.99999994);
            }
        }
        a = start * cell;
        b = end * cell;
        inversePdf = root / (total * float(dims.x * dims.y));
    }

    // Condition on the *current level-zero* texels within the chosen cell.
    // A small, unaligned sprite is handled here without leaking neighbors.
    ivec2 extent = b - a;
    float n = float(extent.x * extent.y);
    float flux = 0.0;
    for (int y = a.y; y < b.y; ++y)
        for (int x = a.x; x < b.x; ++x)
            flux += luma(emissiveAtlasTexel(ivec2(x, y)).rgb);
    vec2 pixel;
    if (flux > 0.0) {
        float prior = flux / (32.0 * n);
        float total = flux + prior * n;
        float draw = random.x * total;
        ivec2 chosen = b - 1;
        float weight = prior;
        bool found = false;
        for (int y = a.y; y < b.y && !found; ++y) {
            for (int x = a.x; x < b.x; ++x) {
                weight = prior + luma(emissiveAtlasTexel(ivec2(x, y)).rgb);
                if (draw < weight || all(equal(ivec2(x, y), b - 1))) {
                    chosen = ivec2(x, y);
                    found = true;
                    break;
                }
                draw -= weight;
            }
        }
        pixel = vec2(chosen) + vec2(clamp(draw / weight, 0.0, 0.99999994), random.y);
        inversePdf *= total / (weight * n);
    } else {
        pixel = vec2(a) + random * vec2(extent);
    }
    vec2 uv = (pixel - vec2(lo)) / vec2(span);
    uint xf = (desc >> 22u) & 7u;
    if ((xf & 2u) != 0u) uv.x = 1.0 - uv.x;
    if ((xf & 1u) != 0u) uv.y = 1.0 - uv.y;
    return (xf & 4u) != 0u ? uv.yx : uv;
}

#endif
