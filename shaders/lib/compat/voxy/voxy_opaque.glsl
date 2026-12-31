// Voxy opaque LOD fragment patch: writes native packed G-Buffer (colortex1, colortex2).
// Appended to Voxy's #version 460 core quads.frag.
#include "/lib/surface/GBufferEncoding.glsl"
layout(location = 0) out uvec2 materialOut;
layout(location = 1) out uvec2 surfaceOut;

vec2 voxyOctEncode(vec3 n) {
    n /= (abs(n.x) + abs(n.y) + abs(n.z) + 1e-8);
    if (n.z < 0.0) {
        vec2 s = vec2(n.x >= 0.0 ? 1.0 : -1.0, n.y >= 0.0 ? 1.0 : -1.0);
        n.xy = (1.0 - abs(n.yx)) * s;
    }
    return n.xy * 0.5 + 0.5;
}

uint voxyPackNormal16(vec3 n) {
    uvec2 q = uvec2(round(clamp(voxyOctEncode(n), 0.0, 1.0) * 254.0));
    return q.x | (q.y << 8u);
}

uvec2 voxyPackGBuffer1(vec3 normal, vec2 lightmap) {
    uint n16 = voxyPackNormal16(normal);
    return uvec2(n16 | (n16 << 16u), packGBufferLight(lightmap, 1.0, false));
}

void voxy_emitFragment(VoxyFragmentParameters parameters) {
    vec3 albedo = clamp(parameters.sampledColour.rgb * parameters.tinting.rgb, 0.0, 1.0);
    vec3 normal = vec3(
        float((parameters.face >> 1u) == 2u),
        float((parameters.face >> 1u) == 0u),
        float((parameters.face >> 1u) == 1u)
    ) * (float(int(parameters.face) & 1) * 2.0 - 1.0);
    vec2 lm = clamp((parameters.lightMap * 256.0 - 8.0) * (1.0 / 232.0), 0.0, 1.0);
    bool leaves = parameters.customId == 10002u;
    float emission = 0.0;
    if (parameters.customId == 10004u || parameters.customId == 20100u) {
        vec3 lin = pow(max(albedo, vec3(0.0)), vec3(2.2));
        float peak = max(lin.r, max(lin.g, lin.b));
        emission = pow(clamp((peak - 0.15) * (1.0 / 0.85), 0.0, 1.0), 1.5);
    }
    materialOut = packGBuffer0(albedo, 1.0, 0.04, emission, 0.0, leaves, 1.0, false, false);
    surfaceOut = voxyPackGBuffer1(normal, lm);
}
