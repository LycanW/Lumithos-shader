#ifndef LIB_EMITTER_SUPPORT_GLSL
#define LIB_EMITTER_SUPPORT_GLSL
#include "/lib/lighting/EmitterDomain.glsl"

// Clip each of the three edges against the open source texel. Endpoints
// and the texel corners inside the triangle span the whole intersection,
// including rank-one UV maps. Work in barycentric rather than atlas space.
void supportEdge(vec2 a, vec2 b, vec2 p, vec2 q, inout vec3 sum) {
    vec2 e = b-a;
    vec2 inv = 1.0 / mix(e,vec2(1.0),equal(e,vec2(0.0)));
    vec2 r = -a*inv, t = (1.0-a)*inv;
    vec2 l = mix(min(r,t),vec2(0),equal(e,vec2(0)));
    vec2 h = mix(max(r,t),vec2(1),equal(e,vec2(0)));
    if (any(bvec2(e.x == 0.0 && (a.x < 0.0 || a.x >= 1.0),
                  e.y == 0.0 && (a.y < 0.0 || a.y >= 1.0)))) return;
    float lo = max(0.0,maxOf(l)), hi = min(1.0,minOf(h));
    if (hi > lo) sum += vec3(mix(p,q,0.5*(hi+lo)),1);
}

bool texelInterior(vec2 a, vec2 b, vec2 c, out vec2 w, out float margin) {
    vec3 sum = vec3(0);
    supportEdge(a,b,vec2(0),vec2(1,0),sum);
    supportEdge(b,c,vec2(1,0),vec2(0,1),sum);
    supportEdge(c,a,vec2(0,1),vec2(0),sum);
    vec2 u = b-a, v = c-a;
    float det = u.x*v.y - u.y*v.x;
    if (det != 0.0) {
        for (int k = 0; k < 4; ++k) {
            vec2 d = vec2(k&1,k>>1)-a;
            vec2 s = vec2(d.x*v.y-d.y*v.x,d.y*u.x-d.x*u.y)/det;
            if (minOf(s) >= 0.0 && s.x+s.y <= 1.0) sum += vec3(s,1);
        }
    }
    if (sum.z == 0.0) return false;
    w = sum.xy/sum.z;
    vec2 x = a+u*w.x+v*w.y;
    vec2 rate = abs(u)+abs(v);
    vec2 dist = mix(min(x,1.0-x)/max(rate,vec2(1e-20)),vec2(1),equal(rate,vec2(0)));
    margin = 0.25 * min(minOf(dist),min(minOf(w),1.0-w.x-w.y));
    return margin > 0.0;
}

// Each workgroup walks 8x8 tiles. Each lane tests one texel, not a UV
// bounding rectangle. Atlas sums can discard empty rows of PBR tiles.
// Distinct source texels compete by their atlas coordinates, never by
// the lane that happened to finish first.
shared uint supportPixel;
shared vec4 supportRect;
shared vec4 supportLight;

bool findEmitterSupport(EmitterDomain d, int part, int parts, out vec4 rect, out vec4 value) {
    uint lane = gl_LocalInvocationIndex;
    ivec2 spec = textureSize(lumiSpecAtlas,0);
    ivec2 size = sceneAtlasSize();
    uint layer = d.desc;
    do {
        vec2 p = vec2(0), q = vec2(1,0), r = d.quad ? vec2(1) : vec2(0,1), s = vec2(0,1);
        vec2 a = d.a, b = d.b, c = d.c, e = a+c-b;
        if (layer != 0u) emitterCorners(layer,p,q,r,s,a,b,c,e);
        vec2 firstUV = a, first = p;
        bool stack = d.desc != 0u && nextFaceMaterial(d.desc) != 0u;
        for (uint halfId = 0u; halfId <= uint(d.quad); ++halfId) {
            if (halfId == 1u) {
                a = c; b = e; p = r; q = s;
                c = firstUV; r = first;
            }
            if (!stack && d.block <= 0.0 && !triAtlasMayEmit(a,b,c,size)) continue;
            vec2 x = a*vec2(size), y = b*vec2(size), z = c*vec2(size);
            ivec2 lo = clamp(ivec2(floor(min(x,min(y,z)))),ivec2(0),size-1);
            ivec2 hi = clamp(ivec2(ceil(max(x,max(y,z)))),lo+1,size);
            ivec2 tiles = (hi-lo+7)/8;
            if (lane == 0u) supportPixel = 0xffffffffu;
            barrier();
            vec4 candidate = vec4(0), light = vec4(0);
            uint pixel = 0xffffffffu;
            for (int i = part; i < tiles.x*tiles.y; i += parts) {
                ivec2 origin = lo+8*ivec2(i%tiles.x,i/tiles.x);
                ivec2 corner = min(origin+8,hi);
                if (!stack && d.block <= 0.0) {
                    ivec2 cell = lightList.atlasLayout.zw;
                    if (emitterAtlasRect(origin/cell,(corner+cell-1)/cell).w == 0u) continue;
                }
                ivec2 texel = origin+ivec2(lane&7u,lane>>3u);
                if (any(greaterThanEqual(texel,hi))) continue;
                if (!stack && d.block <= 0.0 && emissiveAtlasTexel(texel).w == 0.0) continue;
                vec2 w;
                float margin;
                vec2 o = vec2(texel);
                if (!texelInterior(x-o,y-o,z-o,w,margin)) continue;
                vec2 st = p + (q-p)*w.x + (r-p)*w.y;
                vec4 v = emitterPoint(d,st,spec);
                if (v.a == 0.0) continue;
                if (stack) margin = min(margin,0.125/float(max(size.x,size.y)));
                vec4 bounds = vec4(st-margin,st+margin);
                // Recover the entire texel on affine single-layer quads.
                // For rotated/sheared or layered charts retain the interior.
                if (d.quad && !stack && d.desc == 0u && d.b.x != d.a.x &&
                    d.b.y == d.a.y && d.c.x == d.b.x && d.c.y != d.a.y) {
                    vec2 inv = 1.0/((d.c-d.a)*vec2(size));
                    vec2 p0 = (o-d.a*vec2(size))*inv;
                    vec2 p1 = p0+inv;
                    bounds = clamp(vec4(min(p0,p1),max(p0,p1)),vec4(0),vec4(1));
                }
                if (any(lessThanEqual(bounds.zw,bounds.xy))) continue;
                pixel = uint(texel.y*size.x+texel.x);
                candidate = bounds;
                light = v;
                atomicMin(supportPixel,pixel);
                break;
            }
            barrier();
            if (pixel == supportPixel && pixel != 0xffffffffu) {
                supportRect = candidate;
                supportLight = light;
            }
            barrier();
            if (supportPixel != 0xffffffffu) {
                rect = supportRect;
                value = supportLight;
                return true;
            }
        }
        if (layer != 0u) layer = nextFaceMaterial(layer);
    } while (layer != 0u);
    return false;
}
#endif
