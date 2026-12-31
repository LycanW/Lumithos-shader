#include "/lib/surface/Lightmap.glsl"
#include "/lib/frame/Projection.glsl"

in vec4 at_tangent;
#ifndef TRANSLUCENT_ENTITY
in vec2 mc_Entity;
in vec4 at_midBlock;
uniform int renderStage;
#endif

out vec2  vTexCoord;
out vec4  vColor;
out vec3  vGeoNormal;
out vec4  vTangent;
out vec3  vWorldPos;
out float vSkyLight;
#ifndef TRANSLUCENT_ENTITY
out float vBlockEmit;
flat out int vMatId;
#endif

void main() {
    vec4 viewPos = gl_ModelViewMatrix * gl_Vertex;
    vec4 clipPos = gl_ProjectionMatrix * viewPos;
    gl_Position = applyRenderScaleClip(clipPos, true);

    vWorldPos  = (gbufferModelViewInverse * viewPos).xyz;
    vGeoNormal = normalize(mat3(gbufferModelViewInverse) * normalize(gl_NormalMatrix * gl_Normal));
    vTangent = vec4(mat3(gbufferModelViewInverse) * (gl_NormalMatrix * at_tangent.xyz), at_tangent.w);
    vTexCoord  = (gl_TextureMatrix[0] * gl_MultiTexCoord0).xy;
    vColor     = gl_Color;
    vSkyLight  = decodeLightmapChannel(gl_MultiTexCoord1.y);

    #ifndef TRANSLUCENT_ENTITY
        if (renderStage == MC_RENDER_STAGE_TERRAIN_TRANSLUCENT) vColor.a = 1.0;
        int id = int(mc_Entity.x + 0.5);
        vMatId = (id == 10001) ? 1 : ((id == 10003) ? 2 : 0);
        // On fluid faces Iris supplies the host block's emission (e.g. waterlogged amethyst).
        vBlockEmit = vMatId == 1 ? 0.0 : saturate(at_midBlock.w / 15.0);
    #endif
}
