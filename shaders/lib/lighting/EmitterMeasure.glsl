#ifndef LIB_EMITTER_MEASURE_GLSL
#define LIB_EMITTER_MEASURE_GLSL
#include "/lib/core/Color.glsl"
#include "/lib/lighting/EmitterGeometry.glsl"
#include "/lib/lighting/EmitterAtlas.glsl"

// Sampling weights are estimates. A zero estimate requires a coverage
// test against the source texels before it may remove a face from the PDF.
vec4 luminousPoint(vec2 uv, ivec2 specSize, vec3 tint, float block, bool trans) {
    vec4 tex = textureLod(lumiBlockAtlas,uv,0.0);
    if (tex.a < 0.1) return vec4(0);
    vec3 rgb = srgbToLinear(tex.rgb*tint);
    bool authored;
    float emission = lightTexelEmission(uv,specSize,block * (trans ? tex.a : 1.0),rgb,authored);
    return vec4(rgb*emission,emission);
}

// Use the open intersection of a static texel and the mapped triangle.
// In particular a single point shared by neighbouring tiles has zero area.
bool texelOnEdge(vec2 a, vec2 b, vec2 point, float winding) {
    vec2 edge = b-a;
    vec2 normal = vec2(-edge.y,edge.x)*winding;
    return dot(point-a,normal)+dot(abs(normal),vec2(0.5)) > 0.0;
}

bool texelOnTriangle(vec2 a, vec2 b, vec2 c, vec2 point) {
    vec2 u = b-a, v = c-a;
    float d = sign(u.x*v.y-u.y*v.x);
    if (d == 0.0) {
        // A constant UV, or a line with a varying material in one axis,
        // can still cover a finite triangle in world space.
        vec2 e = dot(u,u) > dot(v,v) ? u : v;
        if (e.x == 0.0 || e.y == 0.0) return true;
        vec2 n = vec2(-e.y,e.x);
        return abs(dot(point-a,n)) < dot(abs(n),vec2(0.5));
    }
    return texelOnEdge(a,b,point,d) && texelOnEdge(b,c,point,d) && texelOnEdge(c,a,point,d);
}

vec4 sparseTriangleMoment(vec2 a, vec2 b, vec2 c, vec3 tint, float block, bool trans) {
    vec2 size = vec2(sceneAtlasSize());
    ivec2 spec = textureSize(lumiSpecAtlas,0);
    a *= size; b *= size; c *= size;
    ivec2 lo = clamp(ivec2(floor(min(a,min(b,c)))),ivec2(0),ivec2(size)-1);
    ivec2 hi = clamp(ivec2(ceil(max(a,max(b,c)))),lo+1,ivec2(size));
    vec4 sum = vec4(0);
    for (int y = lo.y; y < hi.y; ++y)
    for (int x = lo.x; x < hi.x; ++x) {
        vec2 p = vec2(x,y)+0.5;
        vec4 moment = luminousPoint(p/size,spec,tint,block,trans);
        if (moment.w > 0.0 && texelOnTriangle(a,b,c,p)) sum += moment;
    }
    vec2 u = b-a, v = c-a;
    float area = 0.5*abs(u.x*v.y-u.y*v.x);
    return sum/max(area,1.0);
}

vec4 triangleMoment(vec2 a, vec2 b, vec2 c, vec3 tint, float block, bool trans, out vec2 center) {
    center = vec2(1.0/3.0);
    if (block == 0.0 && !triAtlasMayEmit(a,b,c,sceneAtlasSize())) return vec4(0);
    const vec2 bary[6] = vec2[6](vec2(1.0/3.0),vec2(0.6,0.2),vec2(0.2,0.6),
                                  vec2(0.2),vec2(0.76,0.12),vec2(0.12,0.76));
    vec4 sum = vec4(0);
    vec2 weighted = vec2(0);
    ivec2 spec = textureSize(lumiSpecAtlas,0);
    for (int s = 0; s < 6; ++s) {
        vec2 st = bary[s];
        vec4 value = luminousPoint(a*(1.0-st.x-st.y)+b*st.x+c*st.y,spec,tint,block,trans);
        weighted += st*luma(value.rgb);
        sum += value;
    }
    float mass = luma(sum.rgb);
    if (mass <= 0.0) return sparseTriangleMoment(a,b,c,tint,block,trans);
    center = weighted/mass;
    return sum/6.0;
}

// Complete block faces retain the compact atlas path. A non-affine face
// is measured on its actual diagonal, using the two captured materials.
vec4 measureFaceLayer(uint desc, uint tintWord, out float block) {
    block = float(faceEmissionLevel(desc))/15.0;
    bool trans = faceIsTranslucent(desc);
    vec3 tint = unpackFaceTint(tintWord,faceIsTinted(desc));
    if (extendedFace(desc)) {
        uint id = faceRecord(desc);
        vec4 a = uintBitsToFloat(FACE_DATA(id,0u));
        vec4 b = uintBitsToFloat(FACE_DATA(id,1u));
        uvec4 meta = FACE_DATA(id,2u);
        float other = float((meta.x>>27u)&15u)/15.0;
        vec2 center;
        vec4 left = triangleMoment(a.xy,a.zw,b.xy,unpackFaceTint(meta.z,faceIsTinted(desc)),block,trans,center);
        vec4 right = triangleMoment(b.xy,b.zw,a.xy,unpackFaceTint(meta.w,meta.x>>31u != 0u),other,trans,center);
        block = max(block,other);
        return (left+right)*0.5;
    }
    ivec2 size = sceneAtlasSize();
    if (block <= 0.0) {
        vec4 m = cubeEmitterMoment(desc,size);
        m.rgb *= srgbToLinear(tint);
        return vec4(m.rgb,maxOf(m.rgb)/max(m.a,1e-20));
    }
    vec2 inv = 1.0/vec2(size);
    ivec2 spec = textureSize(lumiSpecAtlas,0);
    vec4 sum = vec4(0);
    for (int i = 0; i < 4; ++i) {
        vec2 st = vec2(i & 1, i >> 1)*0.5+0.25;
        sum += luminousPoint(compactFaceUV(desc,st,inv),spec,tint,block,trans);
    }
    if (luma(sum.rgb) > 0.0) return sum*0.25;
    vec2 a = compactFaceUV(desc,vec2(0),inv);
    vec2 b = compactFaceUV(desc,vec2(1,0),inv);
    vec2 c = compactFaceUV(desc,vec2(1),inv);
    vec2 d = compactFaceUV(desc,vec2(0,1),inv);
    return 0.5*(sparseTriangleMoment(a,b,c,tint,block,trans)+sparseTriangleMoment(c,d,a,tint,block,trans));
}

// A stack of cutouts samples one geometric square. Sum its proposal
// weights without duplicating the square or its area density.
vec4 measureFace(uint desc, uint tintWord, out float block) {
    vec4 value = vec4(0);
    block = 0.0;
    do {
        float level;
        value += measureFaceLayer(desc,tintWord,level);
        block = max(block,level);
        desc = nextFaceMaterial(desc);
    } while (desc != 0u);
    return value;
}

vec3 measurePrimitive(uint id, ScenePrim pr, out vec3 center, out float area) {
    center = vec3(0.5);
    area = 0.0;
    if (scenePrimWater(pr.material.w) || sceneSourceIndex(id, pr.material) != id) return vec3(0);
    vec3 p, e1, e2, tint;
    vec2 a,b,c;
    float block;
    bool trans;
    uint next;
    unpackScenePrim(pr,p,e1,e2,a,b,c,tint,block,trans,next);
    bool quad = isSceneQuad(pr.traversal.x);
    area = emitterPrimitiveArea(length(cross(e1,e2)),quad);
    vec2 s;
    vec3 value = triangleMoment(a,b,c,tint,block,trans,s).rgb;
    vec3 point = p + s.x*e1 + s.y*e2;
    if (quad) {
        vec3 other = triangleMoment(c,a+c-b,a,tint,block,trans,s).rgb;
        vec3 opposite = p + e2 - s.x*e1 - s.y*e2;
        point = mix(point,opposite,luma(other)/max(luma(value+other),1e-30));
        value = 0.5*(value+other);
    }
    // The light-grid key belongs to the owner, the sampled position
    // below is never clipped to that key's unit cube.
    center = clamp(point,vec3(0.02),vec3(0.98));
    return value*area;
}

bool voxelEmits(uint slot) {
    SurfaceVoxel sv = readSurface(slot);
    for (int i = 0; i < 6; ++i) {
        float block;
        if (sv.face[i] != 0u && luma(measureFace(sv.face[i],sv.tintAndSky,block).rgb) > 0.0) return true;
    }
    uint id = sv.primHead;
    while (id != PRIM_END) {
        ScenePrim pr = readScenePrimitive(id);
        vec3 center;
        float area;
        if (luma(measurePrimitive(id,pr,center,area)) > 0.0) return true;
        id = pr.traversal.y;
    }
    return false;
}
#endif
