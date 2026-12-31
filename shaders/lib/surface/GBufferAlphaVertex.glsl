#include "/lib/frame/Projection.glsl"

out vec2 vTexCoord;
out vec2 vLightmap;
out vec4 vColor;
#ifdef TRANSLUCENT_HAND
out vec3 vGeoNormal;
#endif

void main() {
    vec4 clipPos = ftransform();
    #ifdef TRANSLUCENT_HAND
        clipPos = applyRenderScaleClip(clipPos, false);
        vGeoNormal = normalize(mat3(gbufferModelViewInverse) * normalize(gl_NormalMatrix * gl_Normal));
    #else
        clipPos = applyRenderScaleClip(clipPos, true);
    #endif
    gl_Position = clipPos;
    vTexCoord = (gl_TextureMatrix[0] * gl_MultiTexCoord0).xy;
    vLightmap = gl_MultiTexCoord1.xy * (1.0 / 256.0);
    vColor = gl_Color;
}
