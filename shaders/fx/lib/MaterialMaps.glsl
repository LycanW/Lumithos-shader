#ifndef LIB_MATERIAL_MAPS_GLSL
#define LIB_MATERIAL_MAPS_GLSL

vec4 fetchLabPBRSpec(sampler2D atlas, vec2 uv) {
    ivec2 size = textureSize(atlas, 0);
    ivec2 px = clamp(ivec2(fract(uv) * vec2(size)), ivec2(0), size - 1);
    return texelFetch(atlas, px, 0);
}

// Filter smoothness but preserve discrete metal IDs and emission codes.
vec4 sampleLabPBRSpec(sampler2D atlas, vec2 uv) {
    vec4 material = fetchLabPBRSpec(atlas, uv);
    material.r = texture(atlas, uv).r;
    return material;
}

vec4 sampleLabPBRSpec(sampler2D atlas, vec2 uv, vec2 uvDx, vec2 uvDy) {
    vec4 material = fetchLabPBRSpec(atlas, uv);
    material.r = textureGrad(atlas, uv, uvDx, uvDy).r;
    return material;
}

// Iris supplies B = 1 for a missing normal map. An authored zero is full occlusion.
float labPBRMaterialAO(vec4 normalSample) {
    return normalSample.b;
}

vec3 applyLabPBRNormal(vec3 baseNormal, vec4 tangent, vec2 normalRG) {
    vec2 xy = normalRG * 2.0 - 1.0;
    vec3 T = tangent.xyz - baseNormal * dot(tangent.xyz, baseNormal);
    if (dot(xy, xy) <= 1e-4 || dot(T, T) <= 1e-8) return baseNormal;
    T = normalize(T);
    vec3 B = cross(baseNormal, T) * (tangent.w < 0.0 ? -1.0 : 1.0);
    return normalize(T * xy.x + B * xy.y + baseNormal * sqrt(max(0.0, 1.0 - dot(xy, xy))));
}

#endif
