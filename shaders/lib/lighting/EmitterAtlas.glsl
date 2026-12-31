#ifndef LIB_EMITTER_ATLAS_GLSL
#define LIB_EMITTER_ATLAS_GLSL

#include "/lib/core/Color.glsl"
#include "/lib/surface/LabPBR.glsl"

#include "/lib/scene/SceneGeo.glsl"
#include "/lib/lighting/EmitterStorage.glsl"

// A shared summed-area table over the block atlas. One material distribution
// serves every voxel that uses the same sprite (including rotated faces).
const float EMITTER_ATLAS_SCALE = 16383.0;

uvec4 readEmitterAtlasSum(int i) {
    uint base = LIGHT_TAIL_ATLAS_BASE + 2u * uint(i);
    return uvec4(lightList.tail[base], lightList.tail[base + 1u]);
}

void writeEmitterAtlasSum(int i, uvec4 v) {
    uint base = LIGHT_TAIL_ATLAS_BASE + 2u * uint(i);
    lightList.tail[base] = v.xy;
    lightList.tail[base + 1u] = v.zw;
}

float lightTexelEmission(vec2 uv, ivec2 specSize, float blockEmit, vec3 albedo, out bool authored) {
    vec2 ga = fetchSceneSpecular(uv, specSize).ga;
    float pbr = decodeLabPBREmission(ga.y);
    authored = pbr > 0.0;
    return surfaceEmission(pbr, blockEmit, ga.x, albedo);
}

vec4 emissiveAtlasTexel(ivec2 p) {
    float emission = decodeLabPBREmission(texelFetch(lumiSpecAtlas, p, 0).a);
    if (emission <= 0.0) return vec4(0.0);
    vec4 tex = texelFetch(lumiBlockAtlas, p, 0);
    if (tex.a < 0.1) return vec4(0.0);
    vec3 radiance = srgbToLinear(tex.rgb) * emission;
    return vec4(radiance, float(maxOf(radiance) > 0.0));
}

void cubeEmitterBounds(uint desc, ivec2 atlasPixels, out ivec2 lo, out ivec2 hi) {
    ivec2 tile = ivec2(faceTile(desc));
    lo = (tile * atlasPixels + EMITTER_ATLAS_GRID / 2) / EMITTER_ATLAS_GRID;
    hi = min(lo + ivec2(faceSizePixels(desc)), atlasPixels);
}

uvec4 emitterAtlasPrefix(ivec2 corner) {
    if (any(lessThanEqual(corner, ivec2(0)))) return uvec4(0u);
    return readEmitterAtlasSum(corner.x - 1 + (corner.y - 1) * EMITTER_ATLAS_GRID);
}

uvec4 emitterAtlasRect(ivec2 lo, ivec2 hi) {
    return emitterAtlasPrefix(hi) - emitterAtlasPrefix(ivec2(lo.x, hi.y))
         - emitterAtlasPrefix(ivec2(hi.x, lo.y)) + emitterAtlasPrefix(lo);
}

// Sum the cells that cover a face. Coarse cells may also contain adjacent sprites.
uvec4 cubeAtlasSum(uint desc, ivec2 atlasPixels, out ivec2 lo, out ivec2 hi,
                   out ivec2 start, out ivec2 end) {
    if (any(notEqual(atlasPixels, lightList.atlasLayout.xy))) return uvec4(0u);
    cubeEmitterBounds(desc, atlasPixels, lo, hi);
    if (any(greaterThanEqual(lo, hi))) return uvec4(0u);
    ivec2 cell = lightList.atlasLayout.zw;
    start = lo / cell;
    end = (hi + cell - 1) / cell;
    return emitterAtlasRect(start, end);
}

bool cubeAtlasMayEmit(uint desc, ivec2 atlasPixels) {
    if (extendedFace(desc)) return true;
    ivec2 lo, hi, start, end;
    return cubeAtlasSum(desc, atlasPixels, lo, hi, start, end).w != 0u;
}

bool triAtlasMacroMayEmit(vec2 uv0, vec2 uv1, vec2 uv2, ivec2 atlasPixels) {
    if (any(notEqual(atlasPixels, lightList.atlasLayout.xy))) return false;
    vec2 loF = min(uv0, min(uv1, uv2)) * vec2(atlasPixels);
    vec2 hiF = max(uv0, max(uv1, uv2)) * vec2(atlasPixels);
    ivec2 lo = clamp(ivec2(floor(loF)), ivec2(0), atlasPixels - 1);
    ivec2 hi = clamp(ivec2(ceil(hiF)), lo + 1, atlasPixels);
    ivec2 cell = lightList.atlasLayout.zw;
    ivec2 mLo = (lo / cell) >> 3;
    ivec2 mHi = ((hi + cell - 1) / cell - 1) >> 3;
    for (int my = mLo.y; my <= mHi.y; ++my) {
        for (int mx = mLo.x; mx <= mHi.x; ++mx) {
            uint macroIdx = uint(my * 64 + mx);
            if ((lightList.emitMacroMask[macroIdx >> 5u] & (1u << (macroIdx & 31u))) != 0u) return true;
        }
    }
    return false;
}

bool triAtlasMayEmit(vec2 uv0, vec2 uv1, vec2 uv2, ivec2 atlasPixels) {
    if (!triAtlasMacroMayEmit(uv0, uv1, uv2, atlasPixels)) return false;
    vec2 loF = min(uv0, min(uv1, uv2)) * vec2(atlasPixels);
    vec2 hiF = max(uv0, max(uv1, uv2)) * vec2(atlasPixels);
    ivec2 lo = clamp(ivec2(floor(loF)), ivec2(0), atlasPixels - 1);
    ivec2 hi = clamp(ivec2(ceil(hiF)), lo + 1, atlasPixels);
    ivec2 cell = lightList.atlasLayout.zw;
    return emitterAtlasRect(lo / cell, (hi + cell - 1) / cell).w != 0u;
}

// Use the exact half-open pixel rectangle before any normalization or quantization.
vec4 sumEmissiveAtlasRect(ivec2 lo, ivec2 hi) {
    vec4 sum = vec4(0.0);
    for (int y = lo.y; y < hi.y; ++y)
        for (int x = lo.x; x < hi.x; ++x)
            sum += emissiveAtlasTexel(ivec2(x, y));
    return sum;
}

vec4 cubeEmitterMoment(uint desc, ivec2 atlasPixels) {
    ivec2 lo, hi, start, end;
    uvec4 moment = cubeAtlasSum(desc, atlasPixels, lo, hi, start, end);
    if (moment.w == 0u) return vec4(0.0);
    ivec2 cell = lightList.atlasLayout.zw;
    if (all(equal(lo, start * cell)) && all(equal(hi, end * cell))) {
        ivec2 span = end - start;
        return vec4(moment) / (EMITTER_ATLAS_SCALE * float(span.x * span.y));
    }
    // Partial cells must not include the glow of a neighboring sprite.
    vec4 sum = sumEmissiveAtlasRect(lo, hi);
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
