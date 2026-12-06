#include "/lib/TerrainFog.glsl"
#include "/lib/DistantDepth.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
layout(rgba16f) uniform image2D colorimg0;
uniform sampler2D scratchTex;

void main() {
    #if defined(TERRAIN_FOG) && DEBUG_VIEW == 0
    ivec2 px = ivec2(gl_GlobalInvocationID.xy);
    ivec2 res = renderRes();
    if (any(greaterThanEqual(px, res)) || isEyeInWater != 0 || FOG_TOP <= FOG_BOTTOM) return;
    if (texelFetch(depthtex1, px, 0).r < 0.999999 && (texelFetch(colortex1, px, 0).g & (1u << 24u)) != 0u) return;
    vec3 view;
    bool surface = opaqueSceneView(px, view);
    float end = surface ? min(length(view), fogRange) : fogRange;
    vec2 samplePos = (vec2(px) - 2.0) * 0.25;
    ivec2 base = ivec2(floor(samplePos));
    vec2 f = fract(samplePos);
    vec4 fog = vec4(0.0);
    float sum = 0.0;
    for (int i = 0; i < 4; ++i) {
        ivec2 corner = ivec2(i & 1, i >> 1);
        ivec2 q = clamp(base + corner, ivec2(0), (res - 1) / 4);
        vec2 bilinear = mix(1.0 - f, f, vec2(corner));
        float guide = texelFetch(scratchTex, q + ivec2(res.x, 0), 0).r;
        float w = bilinear.x * bilinear.y * exp2(-abs(guide - end) / max(0.7, 0.025 * end));
        fog += w * texelFetch(scratchTex, q, 0);
        sum += w;
    }
    if (sum > 0.03) fog /= sum;
    else {
        if (!surface) view = screenToView(vec3((vec2(px) + 0.5) * texelSize(), 0.5));
        fog = traceTerrainFog(normalize(mat3(gbufferModelViewInverse) * view), end, 0.5, 16);
    }
    vec3 lit = imageLoad(colorimg0, px).rgb;
    imageStore(colorimg0, px, vec4(lit * fog.a + fog.rgb, 1.0));
    #endif
}
