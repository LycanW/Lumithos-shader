#include "/lib/Resources.glsl"

#ifdef BLOCK_PARALLAX
    #if defined(STAGE_TERRAIN) && defined(MC_NORMAL_MAP)
        #define TERRAIN_PARALLAX
    #endif
#endif

#ifdef VSH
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
#endif

#ifdef FSH
    #include "/lib/MaterialMaps.glsl"
    #ifdef TERRAIN_PARALLAX
        #include "/lib/BlockParallax.glsl"
        uniform int renderStage;
        in vec3 vParallaxViewPos;
        flat in vec4 vParallaxBounds;
    #endif
    uniform sampler2D gtexture;
    uniform sampler2D normals;
    uniform sampler2D specular;
    uniform float alphaTestRef = 0.1;

    in vec2 vTexCoord;
    in vec3 vColor;
    in vec3 vGeoNormal;
    in vec4 vTangent;
    in float vSkyLight;
    in float vBlockLight;
    in float vVertexAO;
    in float vBlockEmit;
    in float vIsFoliage;
    in float vNdotV;

    /* RENDERTARGETS: 1,2 */
    layout(location = 0) out uvec2 gbuf0Out;
    layout(location = 1) out uvec2 gbuf1Out;

    void main() {
        if (renderScaleFactor < 1.0 && any(greaterThanEqual(ivec2(gl_FragCoord.xy), renderRes()))) discard;
        // Keep -0.75 sharpening on front faces + render-scale mip compensation while fading at grazing angles.
        float scaleBias = log2(renderScaleFactor);
        float frontMask = smoothstep(0.10, 0.45, vNdotV);
        float mipBias = (-0.75 + scaleBias) * frontMask + (scaleBias * 0.5) * (1.0 - frontMask);
        vec2 materialUV = vTexCoord;
        #ifdef TERRAIN_PARALLAX
            vec3 reliefWallView = vec3(0.0);
            vec2 uvDx = dFdx(vTexCoord);
            vec2 uvDy = dFdy(vTexCoord);
            vec3 posDx = dFdx(vParallaxViewPos);
            vec3 posDy = dFdy(vParallaxViewPos);
        #endif
        #ifdef STAGE_BASIC
            vec4 tex = vec4(1.0);
        #else
            vec4 tex = texture(gtexture, vTexCoord, mipBias);
        #endif

        if (tex.a < alphaTestRef) discard;

        #if defined(MC_NORMAL_MAP) && !defined(STAGE_BASIC)
            vec4 normTex = texture(normals, vTexCoord, mipBias);
            #ifdef TERRAIN_PARALLAX
                float opaqueFade = smoothstep(0.98, 1.0, tex.a);
                if (renderStage == MC_RENDER_STAGE_TERRAIN_SOLID && vIsFoliage < 0.5 && opaqueFade > 0.0) {
                    vec2 reliefUV = traceBlockParallax(normals, vTexCoord, uvDx, uvDy,
                                                       vParallaxViewPos, posDx, posDy, vParallaxBounds, reliefWallView);
                    materialUV = reliefUV;
                    if (opaqueFade < 1.0 && any(notEqual(reliefUV, vTexCoord))) {
                        // Interpolate inside the repeating sprite, not across the atlas
                        // when the relief ray wrapped past a tile boundary.
                        vec2 span = vParallaxBounds.zw - vParallaxBounds.xy;
                        vec2 delta = reliefUV - vTexCoord;
                        delta -= span * round(delta / span);
                        materialUV = vParallaxBounds.xy + mod(vTexCoord - vParallaxBounds.xy + delta * opaqueFade, span);
                    }
                    reliefWallView *= opaqueFade;
                    if (any(notEqual(materialUV, vTexCoord))) {
                        float gradientScale = exp2(mipBias);
                        tex.rgb = textureGrad(gtexture, materialUV, uvDx * gradientScale, uvDy * gradientScale).rgb;
                        normTex = textureGrad(normals, materialUV, uvDx * gradientScale, uvDy * gradientScale);
                    }
                }
            #endif
        #endif

        vec3 albedoSrgb = tex.rgb * vColor;
        vec3 geoNormal = normalize(vGeoNormal);
        if (!gl_FrontFacing) geoNormal = -geoNormal;
        // Snap strictly axis-aligned block faces to exact canonical axes to eliminate
        // camera-rotation floating-point noise from (gbufferModelViewInverse * gl_NormalMatrix).
        vec3 absGeoN = abs(geoNormal);
        if (maxOf(absGeoN) > 0.9999) {
            geoNormal = (absGeoN.x >= absGeoN.y && absGeoN.x >= absGeoN.z)
                ? vec3(geoNormal.x >= 0.0 ? 1.0 : -1.0, 0.0, 0.0)
                : ((absGeoN.y >= absGeoN.z)
                    ? vec3(0.0, geoNormal.y >= 0.0 ? 1.0 : -1.0, 0.0)
                    : vec3(0.0, 0.0, geoNormal.z >= 0.0 ? 1.0 : -1.0));
        }

        vec3 shadeNormal = geoNormal;
        float matAO = 1.0;
        #if defined(MC_NORMAL_MAP) && !defined(STAGE_BASIC)
            shadeNormal = applyLabPBRNormal(geoNormal, vTangent, normTex.rg);
            #ifdef TERRAIN_PARALLAX
                float wallWeight = length(reliefWallView);
                if (wallWeight > 0.0) {
                    vec3 wallNormal = normalize(mat3(gbufferModelViewInverse) * reliefWallView);
                    shadeNormal = normalize(mix(shadeNormal, wallNormal, wallWeight));
                }
            #endif
            // LabPBR 1.3 normals.b encodes micro-surface AO (guard near-zero empty channels).
            if (normTex.b > 0.01) {
                matAO = saturate(normTex.b);
            }
        #endif

        float roughness = 0.92;
        float f0 = 0.04;
        float porosity = 0.0;
        float sss = 0.0;
        float pbrEmit = 0.0;
        #if defined(MC_SPECULAR_MAP) && !defined(STAGE_BASIC)
            #ifdef TERRAIN_PARALLAX
                vec4 specTex = sampleLabPBRSpec(specular, materialUV, uvDx, uvDy);
            #else
                vec4 specTex = sampleLabPBRSpec(specular, materialUV);
            #endif
            decodeLabPBR(specTex, roughness, f0, porosity, sss, pbrEmit);
        #endif

        // Automatic foliage/plant SSS fallback when resource pack doesn't encode specular.b SSS.
        if (vIsFoliage > 0.5 && sss < 0.01) {
            sss = 0.65;
        }

        bool isHand = false;
        #ifdef STAGE_HAND
            isHand = true;
        #endif
        bool isEntity = false;
        #ifdef STAGE_ENTITY
            isEntity = true;
        #endif

        // LabPBR 1.3 rain wetness & porosity: porous sky-exposed blocks darken albedo and smooth roughness.
        if (!isHand && wetness > 1e-3 && !isLabPBRMetal(f0)) {
            float wet = wetness * smoothstep(0.80, 0.96, vSkyLight) * smoothstep(0.15, 0.70, geoNormal.y);
            if (wet > 1e-3) {
                vec3 linAlb = srgbToLinear(albedoSrgb);
                linAlb *= mix(1.0, 0.48, wet * porosity);
                albedoSrgb = linearToSrgb(linAlb);
                roughness = mix(roughness, 0.06, wet * (1.0 - 0.55 * porosity));
            }
        }

        float emission = surfaceEmission(pbrEmit, vBlockEmit, f0, srgbToLinear(albedoSrgb));

        #ifdef STAGE_TERRAIN
            bool gridFace = vIsFoliage < 0.5 && maxOf(absGeoN) > 0.9999;
        #else
            const bool gridFace = false;
        #endif
        gbuf0Out = packGBuffer0(albedoSrgb, roughness, f0, emission, vSkyLight, sss, vIsFoliage > 0.5, matAO, isHand, isEntity);
        gbuf1Out = packGBuffer1(geoNormal, shadeNormal, vec2(vBlockLight, vSkyLight), vVertexAO, gridFace);
    }
#endif
