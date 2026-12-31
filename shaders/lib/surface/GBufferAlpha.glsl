#include "/lib/core/Color.glsl"
#include "/lib/surface/Transmission.glsl"
#include "/lib/frame/Projection.glsl"
#include "/lib/surface/Lightmap.glsl"

#include "/lib/translucency/TranslucentLayer.glsl"
#ifdef TRANSLUCENT_HAND
uniform ivec2 eyeBrightness;
#else
#include "/lib/translucency/LayerAir.glsl"
#endif
uniform sampler2D gtexture;
uniform sampler2D lightmap;

in vec2 vTexCoord;
in vec2 vLightmap;
in vec4 vColor;
#ifdef TRANSLUCENT_HAND
in vec3 vGeoNormal;
#endif

#ifdef TRANSLUCENT_HAND
    /* RENDERTARGETS: 9,13,15 */
#else
    /* RENDERTARGETS: 6,7,14 */
#endif
layout(location = 0) out vec4 layerR;
layout(location = 1) out vec4 layerG;
layout(location = 2) out vec4 layerB;

void main() {
    if (renderScaleFactor < 1.0 && any(greaterThanEqual(ivec2(gl_FragCoord.xy), renderRes()))) discard;
    vec4 tex = texture(gtexture, vTexCoord) * vColor;
    float coverage = saturate(tex.a);
    if (coverage <= 1.0 / 255.0) discard;

    #if defined(LOD_MOD_ACTIVE) && !defined(TRANSLUCENT_HAND)
        ivec2 px = ivec2(gl_FragCoord.xy);
        vec3 lodView;
        if (texelFetch(depthtex1, px, 0).r >= 0.999999 && distantViewAt(LOD_DEPTH_OPAQUE, px, lodView)
            && linearizeDepth(gl_FragCoord.z) > -lodView.z) discard;
    #endif
    vec3 albedo = srgbToLinear(saturate(tex.rgb));
    #ifdef TRANSLUCENT_HAND
        vec3 N = normalize(vGeoNormal);
        if (!gl_FrontFacing) N = -N;
        vec2 handLightmap = handLightmapAtEye(eyeBrightness);
        #ifdef DIFFUSE_PATH_TRACING
            vec3 handGI = diffuseSkyForNormal(N, IRRADIANCE_HAND);
            float directVis = skyVisForNormal(getShadowLightDir());
        #else
            vec3 handGI = rasterBlockLighting(handLightmap.x) + rasterSkyLighting(N, handLightmap.y);
            float directVis = smoothstep(0.42, 0.94, handLightmap.y);
        #endif
        #ifdef LUMITHOS_END
            directVis = 1.0;
        #elif defined(LUMITHOS_OVERWORLD)
            if (handLightmap.y <= 0.0) directVis = 0.0;
        #endif
        vec3 direct = getDirectLightColor() * (max(dot(N, getShadowLightDir()), 0.0) * INV_PI * directVis);
        vec3 lighting = handGI + direct;
        float diffuseOpacity = smoothstep(0.62, 0.98, coverage);
        vec3 T = (1.0 - diffuseOpacity) * evalGlassTransmittance(tex.rgb, coverage);
        writeLayerRGB(albedo * lighting * diffuseOpacity, T, layerR, layerG, layerB);
        layerR.b = any(lessThan(T, vec3(1.0))) ? 1.0 : 0.0;
    #else
        vec3 lighting = srgbToLinear(texture(lightmap, clamp(vLightmap, vec2(0.03125), vec2(0.96875))).rgb);
        vec3 radiance = albedo * lighting;
        vec3 view = screenToView(vec3(gl_FragCoord.xy * texelSize(), gl_FragCoord.z));
        if (isEyeInWater == 1) immerseWaterLayer(view, vec3(0.0), radiance);
        #ifdef LUMI_AIR_PATH
            radiance = worldLayerRadiance(ivec2(gl_FragCoord.xy), view, radiance, vec3(0.0));
        #endif
        writeLayerRGB(radiance * coverage, vec3(1.0 - coverage), layerR, layerG, layerB);
    #endif
}
