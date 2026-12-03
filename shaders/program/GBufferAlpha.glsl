#include "/lib/Resources.glsl"

#ifdef VSH
out vec2 vTexCoord;
out vec2 vLightmap;
out vec4 vColor;

void main() {
    vec4 clipPos = ftransform();
    #ifdef TRANSLUCENT_HAND
        clipPos = applyRenderScaleClip(clipPos, false);
    #else
        clipPos = applyRenderScaleClip(clipPos, true);
    #endif
    gl_Position = clipPos;
    vTexCoord = (gl_TextureMatrix[0] * gl_MultiTexCoord0).xy;
    vLightmap = gl_MultiTexCoord1.xy * (1.0 / 256.0);
    vColor = gl_Color;
}
#endif

#ifdef FSH
uniform sampler2D gtexture;
uniform sampler2D lightmap;

in vec2 vTexCoord;
in vec2 vLightmap;
in vec4 vColor;

#ifdef TRANSLUCENT_HAND
    /* RENDERTARGETS: 9,13 */
#else
    /* RENDERTARGETS: 6,7 */
#endif
layout(location = 0) out vec4 radianceOut;
layout(location = 1) out vec4 transmitOut;

void main() {
    #ifdef RENDER_SCALE_ACTIVE
        if (any(greaterThanEqual(ivec2(gl_FragCoord.xy), renderRes()))) discard;
    #endif
    vec4 tex = texture(gtexture, vTexCoord) * vColor;
    float coverage = saturate(tex.a);
    if (coverage <= 1.0 / 255.0) discard;

    vec3 albedo = srgbToLinear(saturate(tex.rgb));
    vec3 lighting = srgbToLinear(texture(lightmap, clamp(vLightmap, vec2(0.03125), vec2(0.96875))).rgb);
    #ifdef TRANSLUCENT_HAND
        float diffuseOpacity = smoothstep(0.62, 0.98, coverage);
        vec3 T = (1.0 - diffuseOpacity) * evalGlassTransmittance(tex.rgb, coverage);
        radianceOut = vec4(albedo * lighting * diffuseOpacity, 1.0 - luma(T));
        transmitOut = vec4(T, 1.0);
    #else
        radianceOut = vec4(albedo * lighting * coverage, coverage);
        transmitOut = vec4(vec3(1.0 - coverage), 1.0);
    #endif
}
#endif
