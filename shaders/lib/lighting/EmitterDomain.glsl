#ifndef LIB_EMITTER_DOMAIN_GLSL
#define LIB_EMITTER_DOMAIN_GLSL
#include "/lib/lighting/EmitterMaterial.glsl"
#include "/lib/lighting/EmitterTextureSampling.glsl"

struct EmitterDomain {
    uint desc;
    uint tint;
    vec2 a, b, c;
    vec3 color;
    bool quad;
    bool trans;
    bool tiled;
    float block;
    uvec2 size;
};

vec4 emitterPoint(EmitterDomain d, vec2 st, ivec2 specSize) {
    EmitterMaterial mat;
    if (d.desc != 0u) mat = emitterFaceMaterial(d.desc,d.tint,st,0.0);
    else mat = EmitterMaterial(emitterMappedUV(d.a,d.b,d.c,d.quad,st),d.color,d.block,d.trans);
    vec3 color;
    float e = readEmitterMaterial(mat,0.0,specSize,color);
    return vec4(color*e,e);
}

vec2 edgePixels(vec2 u, vec2 v, vec2 pixels) {
    return vec2(maxOf(abs(u*pixels)),maxOf(abs(v*pixels)));
}

const uint MASK_WIDTH = 128u;
const uint MASK_WORDS = MASK_WIDTH * MASK_WIDTH / 32u;

// Keep the native texel lattice for rectangles. A sheared or triangular
// chart can cut across texels, so refine it in parameter space. Only the
// density approximation is limited to this grid, never source membership.
uvec2 emitterLattice(vec2 size) {
    return uvec2(clamp(round(size),vec2(1),vec2(MASK_WIDTH)));
}

// The immediate support check covers at most 256 tiles per half.
// Surfaces larger than this use the cooperative search pass on a miss.
bool largeChart(vec2 a, vec2 b, vec2 c, ivec2 size) {
    vec2 pixels = vec2(size);
    vec2 span = ceil(max(a,max(b,c))*pixels)-floor(min(a,min(b,c))*pixels);
    vec2 tiles = max(ceil(span/8.0),vec2(1));
    return tiles.x * tiles.y > 256.0;
}

bool primitiveDomain(uint id, ScenePrim pr, out EmitterDomain d) {
    if (scenePrimWater(pr.material.w) || sceneSourceIndex(id,pr.material) != id) return false;
    d.desc = 0u;
    d.tint = 0u;
    unpackScenePrimUVs(pr.material,d.a,d.b,d.c);
    d.quad = isSceneQuad(pr.traversal.x);
    d.trans = scenePrimTranslucent(pr.material.w);
    d.block = unpackScenePrimEmission(pr.material.w);
    d.color = unpackUnorm4x8(pr.material.w).rgb;
    ivec2 pixels = sceneAtlasSize();
    if (d.block <= 0.0 && !triAtlasMayEmit(d.a,d.b,d.c,pixels)
        && (!d.quad || !triAtlasMayEmit(d.c,d.a+d.c-d.b,d.a,pixels))) return false;
    d.tiled = largeChart(d.a,d.b,d.c,pixels) || (d.quad && largeChart(d.c,d.a+d.c-d.b,d.a,pixels));
    vec2 u = d.b-d.a, v = d.c-(d.quad ? d.b : d.a);
    vec2 size = edgePixels(u,v,vec2(pixels));
    if (!d.quad) size = vec2(maxOf(size))*8.0;
    else if ((u.x*u.y != 0.0 || v.x*v.y != 0.0)
          || maxOf(abs(fract(d.a*vec2(pixels)+0.5)-0.5)) > 0.02) size *= 8.0;
    d.size = emitterLattice(size);
    return true;
}

// The four canonical corners of one source layer, in captured order.
// st[1] and st[3] identify the actual diagonal under swaps and flips.
void emitterCorners(uint desc, out vec2 p0, out vec2 p1, out vec2 p2, out vec2 p3,
                    out vec2 a, out vec2 b, out vec2 c, out vec2 d) {
    p0 = vec2(0); p1 = vec2(1,0); p2 = vec2(1); p3 = vec2(0,1);
    if (extendedFace(desc)) {
        uint index = faceRecord(desc);
        uvec4 meta = FACE_DATA(index,2u);
        p0 = vec2((meta.x >> 25u) & 1u,(meta.x >> 26u) & 1u);
        p2 = 1.0 - p0;
        bool swapXY = (meta.z & (1u<<29u)) != 0u;
        p1 = swapXY ? vec2(p0.x,p2.y) : vec2(p2.x,p0.y);
        p3 = 1.0 - p1;
        vec4 first = uintBitsToFloat(FACE_DATA(index,0u));
        vec4 last = uintBitsToFloat(FACE_DATA(index,1u));
        a = first.xy; b = first.zw; c = last.xy; d = last.zw;
    } else {
        vec2 inv = 1.0/vec2(sceneAtlasSize());
        a = compactFaceUV(desc,p0,inv);
        b = compactFaceUV(desc,p1,inv);
        c = compactFaceUV(desc,p2,inv);
        d = compactFaceUV(desc,p3,inv);
    }
}

bool faceDomain(uint desc, uint tint, out EmitterDomain d) {
    d.desc = desc;
    d.tint = tint;
    d.a = d.b = d.c = vec2(0);
    d.color = vec3(1);
    d.quad = true;
    d.trans = false;
    d.tiled = false;
    d.block = 0.0;
    ivec2 pixels = sceneAtlasSize();
    vec2 size = vec2(1);
    bool possible = false;
    do {
        d.block = max(d.block,float(faceEmissionLevel(desc))/15.0);
        if (extendedFace(desc)) {
            uint meta = FACE_DATA(faceRecord(desc),2u).x;
            d.block = max(d.block,float((meta>>27u)&15u)/15.0);
            vec2 p,q,r,s,a,b,c,e;
            emitterCorners(desc,p,q,r,s,a,b,c,e);
            d.tiled = d.tiled || largeChart(a,b,c,pixels) || largeChart(c,e,a,pixels);
            possible = possible || triAtlasMayEmit(a,b,c,pixels) || triAtlasMayEmit(c,e,a,pixels);
            vec2 span = max(edgePixels(b-a,e-a,vec2(pixels)),edgePixels(c-e,c-b,vec2(pixels)));
            if (any(greaterThan(abs((a+c)-(b+e))*vec2(pixels),vec2(0.02)))
                || (b.x-a.x)*(b.y-a.y) != 0.0 || (e.x-a.x)*(e.y-a.y) != 0.0
                || maxOf(abs(fract(a*vec2(pixels)+0.5)-0.5)) > 0.02) span *= 8.0;
            size = max(size,q.x == p.x ? span.yx : span);
        } else {
            d.tiled = d.tiled || faceSizePixels(desc) > 128u;
            possible = possible || cubeAtlasMayEmit(desc,pixels);
            size = max(size,vec2(faceSizePixels(desc)));
        }
        desc = nextFaceMaterial(desc);
    } while (desc != 0u);
    d.size = emitterLattice(size);
    return possible || d.block > 0.0;
}
#endif
