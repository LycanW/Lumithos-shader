#ifndef LIB_EMITTER_ATLAS_GLSL
#define LIB_EMITTER_ATLAS_GLSL

#include "/lib/Resources.glsl"

// A shared summed-area table over the block atlas. One material distribution
// serves every voxel that uses the same sprite (including rotated faces).
const int EMITTER_ATLAS_GRID = 512;
const float EMITTER_ATLAS_SCALE = 16383.0;

layout(std430, binding = 11) buffer EmitterAtlas {
    uvec4 buildGroups; // Indirect dispatch for the two prefix-sum passes.
    ivec4 atlasLayout; // Atlas dimensions and texels per integral cell.
    uvec4 sums[];     // Integrated RGB, and emitting-texel occupancy.
} emitterAtlas;

vec4 emissiveAtlasTexel(ivec2 p) {
    float emission = decodeLabPBREmission(texelFetch(colortex15, p, 0).a);
    if (emission <= 0.0) return vec4(0.0);
    vec4 tex = texelFetch(colortex14, p, 0);
    if (tex.a < 0.1) return vec4(0.0);
    vec3 radiance = srgbToLinear(tex.rgb) * emission;
    return vec4(radiance, float(maxOf(radiance) > 0.0));
}

void cubeEmitterBounds(uint desc, ivec2 atlasPixels, out ivec2 lo, out ivec2 hi) {
    ivec2 tile = ivec2(desc & 511u, (desc >> 9u) & 511u);
    lo = (tile * atlasPixels + EMITTER_ATLAS_GRID / 2) / EMITTER_ATLAS_GRID;
    hi = min(lo + ivec2(1u << ((desc >> 18u) & 15u)), atlasPixels);
}

uvec4 emitterAtlasPrefix(ivec2 corner) {
    if (any(lessThanEqual(corner, ivec2(0)))) return uvec4(0u);
    return emitterAtlas.sums[corner.x - 1 + (corner.y - 1) * EMITTER_ATLAS_GRID];
}

uvec4 emitterAtlasRect(ivec2 lo, ivec2 hi) {
    return emitterAtlasPrefix(hi) - emitterAtlasPrefix(ivec2(lo.x, hi.y))
         - emitterAtlasPrefix(ivec2(hi.x, lo.y)) + emitterAtlasPrefix(lo);
}

bool cubeAtlasMayEmit(uint desc, ivec2 atlasPixels) {
    if (any(notEqual(atlasPixels, emitterAtlas.atlasLayout.xy))) return false;
    ivec2 lo, hi;
    cubeEmitterBounds(desc, atlasPixels, lo, hi);
    if (any(greaterThanEqual(lo, hi))) return false;
    ivec2 cell = emitterAtlas.atlasLayout.zw;
    // The coarse cells can include adjacent sprites; prepare2 checks the
    // exact rectangle before publishing a light.
    return emitterAtlasRect(lo / cell, (hi + cell - 1) / cell).w != 0u;
}

vec4 cubeEmitterMoment(uint desc, ivec2 atlasPixels) {
    if (any(notEqual(atlasPixels, emitterAtlas.atlasLayout.xy))) return vec4(0.0);
    ivec2 lo, hi;
    cubeEmitterBounds(desc, atlasPixels, lo, hi);
    if (any(greaterThanEqual(lo, hi))) return vec4(0.0);
    ivec2 cell = emitterAtlas.atlasLayout.zw;
    ivec2 start = lo / cell, end = (hi + cell - 1) / cell;
    uvec4 moment = emitterAtlasRect(start, end);
    if (moment.w == 0u) return vec4(0.0);
    if (all(equal(lo, start * cell)) && all(equal(hi, end * cell))) {
        ivec2 span = end - start;
        return vec4(moment) / (EMITTER_ATLAS_SCALE * float(span.x * span.y));
    }
    // Partial cells must not include the glow of a neighboring sprite.
    vec4 sum = vec4(0.0);
    for (int y = lo.y; y < hi.y; ++y)
        for (int x = lo.x; x < hi.x; ++x)
            sum += emissiveAtlasTexel(ivec2(x, y));
    ivec2 size = hi - lo;
    return sum / float(size.x * size.y);
}

#ifdef STAGE_EMITTER_ATLAS_BUILD
shared uvec4 emitterAtlasScan[128];

uvec4 emitterAtlasExclusiveScan(uvec4 localSum) {
    uint lane = gl_LocalInvocationIndex;
    emitterAtlasScan[lane] = localSum;
    barrier();
    for (uint offset = 1u; offset < 128u; offset <<= 1u) {
        uvec4 previous = lane >= offset ? emitterAtlasScan[lane - offset] : uvec4(0u);
        barrier();
        emitterAtlasScan[lane] += previous;
        barrier();
    }
    return emitterAtlasScan[lane] - localSum;
}
#endif

#endif
