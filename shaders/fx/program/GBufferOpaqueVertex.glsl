#include "/lib/Resources.glsl"

#if defined(BLOCK_PARALLAX) && defined(TERRAIN_SOLID_PASS) && defined(MC_NORMAL_MAP)
    #define TERRAIN_PARALLAX
#endif

    in vec4 at_tangent;
    #ifdef STAGE_TERRAIN
        in vec4 at_midBlock;
        in vec2 mc_Entity;
    #endif

    out vec2 vTexCoord;
    out vec3 vColor;
    out vec3 vGeoNormal;
    out vec4 vTangent;
    out float vSkyLight;
    out float vBlockLight;
    out float vVertexAO;
    out float vBlockEmit;
    out float vIsFoliage;
    out float vNdotV;
    #ifdef TERRAIN_PARALLAX
        in vec2 mc_midTexCoord;
        out vec3 vParallaxViewPos;
        flat out vec4 vParallaxBounds;
    #endif

    void main() {
        vec4 clipPos = ftransform();
        #ifdef STAGE_HAND
            clipPos = applyRenderScaleClip(clipPos, false);
        #else
            clipPos = applyRenderScaleClip(clipPos, true);
        #endif
        gl_Position = clipPos;

        vTexCoord  = (gl_TextureMatrix[0] * gl_MultiTexCoord0).xy;
        vColor     = gl_Color.rgb;
        vec3 viewNormal = normalize(gl_NormalMatrix * gl_Normal);
        vGeoNormal = normalize(mat3(gbufferModelViewInverse) * viewNormal);
        vTangent   = vec4(normalize(mat3(gbufferModelViewInverse) * normalize(gl_NormalMatrix * at_tangent.xyz)), at_tangent.w);
        vec3 viewPos = (gl_ModelViewMatrix * gl_Vertex).xyz;
        #ifdef TERRAIN_PARALLAX
            vec2 center = (gl_TextureMatrix[0] * vec4(mc_midTexCoord, 0.0, 1.0)).xy;
            vec2 extent = abs(vTexCoord - center);
            vParallaxBounds = vec4(center - extent, center + extent);
            vParallaxViewPos = viewPos;
        #endif
        float viewLen = length(viewPos);
        vNdotV     = (viewLen > 1e-5) ? abs(dot(viewNormal, -viewPos / viewLen)) : 1.0;
        vSkyLight  = saturate((gl_MultiTexCoord1.y - 8.0) / 232.0);
        vBlockLight = saturate((gl_MultiTexCoord1.x - 8.0) / 232.0);
        #ifdef STAGE_TERRAIN
            vVertexAO = gl_Color.a; // separateAo: independent of albedo and material AO
            vBlockEmit = saturate(at_midBlock.w / 15.0);
            vIsFoliage = (abs(mc_Entity.x - 10002.0) < 0.5) ? 1.0 : 0.0;
        #else
            vVertexAO = 1.0;
            vBlockEmit = 0.0;
            vIsFoliage = 0.0;
        #endif
    }
