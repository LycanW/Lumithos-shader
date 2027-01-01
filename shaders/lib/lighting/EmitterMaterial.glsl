#ifndef LIB_EMITTER_MATERIAL_GLSL
#define LIB_EMITTER_MATERIAL_GLSL
#include "/lib/lighting/EmitterAtlas.glsl"

struct EmitterMaterial {
    vec2 uv;
    vec3 tint;
    float block;
    bool translucent;
};

// A stack belongs to one oriented face. Evaluate coverage at the same
// canonical point as the ray hit, and never count an occluded lower layer.
EmitterMaterial emitterFaceMaterial(uint desc, uint baseTint, vec2 st, float lod) {
    vec2 inv = 1.0 / vec2(sceneAtlasSize());
    EmitterMaterial m;
    for (;;) {
        uint tint = baseTint;
        bool tinted;
        decodeFaceMaterial(desc,tinted,m.translucent,m.block);
        m.uv = extendedFace(desc) ? mappedFaceUV(faceRecord(desc),st,tint,tinted,m.block)
                                  : compactFaceUV(desc,st,inv);
        m.tint = unpackFaceTint(tint,tinted);
        desc = nextFaceMaterial(desc);
        if (desc == 0u || textureLod(lumiBlockAtlas,m.uv,lod).a >= 0.1) break;
    }
    return m;
}

vec2 emitterMappedUV(vec2 a, vec2 b, vec2 c, bool quad, vec2 st) {
    float u = quad ? st.x - st.y : st.x;
    return a * (1.0 - u - st.y) + b * u + c * st.y;
}

float readEmitterMaterial(EmitterMaterial m, float lod, ivec2 specSize, out vec3 albedo) {
    vec4 tex = textureLod(lumiBlockAtlas,m.uv,lod);
    albedo = vec3(0);
    if (tex.a < 0.1) return 0.0;
    albedo = srgbToLinear(tex.rgb * m.tint);
    if (maxOf(albedo) <= 0.0) return 0.0;
    bool authored;
    return lightTexelEmission(m.uv,specSize,m.block * (m.translucent ? tex.a : 1.0),albedo,authored);
}
#endif
