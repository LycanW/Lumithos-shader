#ifndef LIB_EMITTER_TEXTURE_SAMPLING_GLSL
#define LIB_EMITTER_TEXTURE_SAMPLING_GLSL

#include "/lib/EmitterAtlas.glsl"

float emitterMaterialMass(ivec2 lo, ivec2 hi, float prior) {
    return luma(vec3(emitterAtlasRect(lo, hi).rgb))
         + prior * float((hi.x - lo.x) * (hi.y - lo.y));
}

// Bisect a scalar interval. Dynamic vector subscripts in the loop condition
// can keep a 1-cell interval alive on the NVIDIA OpenGL compiler.
int sampleEmitterAxis(ivec2 start, ivec2 end, bool splitX, float prior,
                      inout float total, inout float u) {
    int lo = splitX ? start.x : start.y;
    int hi = splitX ? end.x : end.y;
    // ceil(log2(width)) splits suffice, including non-power-of-two sprites.
    for (int level = findMSB(hi - lo - 1); level >= 0 && hi - lo > 1; --level) {
        int mid = (hi + lo) / 2;
        ivec2 a = splitX ? ivec2(lo, start.y) : ivec2(start.x, lo);
        ivec2 b = splitX ? ivec2(mid, end.y) : ivec2(end.x, mid);
        float left = emitterMaterialMass(a, b, prior);
        float draw = u * total;
        if (draw < left) {
            hi = mid;
            total = left;
        } else {
            lo = mid;
            draw -= left;
            total -= left;
        }
        u = clamp(draw / total, 0.0, 0.99999994);
    }
    return lo;
}

// Warp a uniform surface point into a luminous part of the selected face.
// Return 1 / PDF relative to uniform unit-face area, including the dark
// fallback prior, so the direct-light estimator remains unbiased.
vec2 sampleMaterialFace(uint desc, vec2 random, out float inversePdf) {
    ivec2 size = lightList.atlasLayout.xy;
    ivec2 cell = lightList.atlasLayout.zw;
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
        start.x = sampleEmitterAxis(start, end, true, prior, total, random.x);
        end.x = start.x + 1;
        start.y = sampleEmitterAxis(start, end, false, prior, total, random.y);
        end.y = start.y + 1;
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
    uint xf = faceUVTransform(desc);
    if ((xf & 2u) != 0u) uv.x = 1.0 - uv.x;
    if ((xf & 1u) != 0u) uv.y = 1.0 - uv.y;
    return (xf & 4u) != 0u ? uv.yx : uv;
}

#endif
