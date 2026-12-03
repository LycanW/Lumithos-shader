#version 430 compatibility

#include "/lib/Resources.glsl"

in vec4 vColor;

/* RENDERTARGETS: 6,7 */
layout(location = 0) out vec4 radianceOut;
layout(location = 1) out vec4 transmitOut;

void main() {
    #ifdef RENDER_SCALE_ACTIVE
        if (any(greaterThanEqual(ivec2(gl_FragCoord.xy), renderRes()))) discard;
    #endif
    radianceOut = vec4(srgbToLinear(vColor.rgb) * vColor.a, vColor.a);
    transmitOut = vec4(vec3(1.0 - vColor.a), 1.0);
}
