#define STAGE_COMPUTE
#define LUMI_TRACE_ENTITIES
#define LUMI_VISIBLE_SKY
#include "/program/IrisBindings.glsl"
#include "/lib/surface/GGX.glsl"
#include "/lib/frame/Projection.glsl"
#include "/lib/translucency/WaterSurface.glsl"
#include "/lib/sampling/SpecularTrace.glsl"
#include "/lib/environment/MirrorSky.glsl"
#include "/lib/translucency/TranslucentSSR.glsl"
#include "/lib/translucency/SubmergedInterface.glsl"
#include "/lib/compat/DistantTranslucent.glsl"

// Voxy renders its translucent pass during opaque G-Buffer generation, before
// deferred lighting and the Hi-Z depth pyramid exist. voxy_translucent.glsl stages
// the nearest translucent surface into colortex6/7; this pass consumes and shades it
// right before native translucency so Voxy water/glass matches DH/native quality.
layout(local_size_x = 8, local_size_y = 8) in;
layout(rgba16f) uniform writeonly image2D colorimg3;
layout(rgba16f) uniform image2D colorimg4;
#ifdef VOXY
layout(rgba16f) uniform image2D colorimg6;
layout(rgba16f) uniform image2D colorimg7;
layout(rg16f) uniform writeonly image2D colorimg14;
#endif

void main() {
    ivec2 px = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(px, renderRes()))) return;
#ifdef VOXY
    vec4 raw0 = imageLoad(colorimg6, px);
    if (raw0.a <= 0.0) return;
    vec4 raw1 = imageLoad(colorimg7, px);
    imageStore(colorimg6, px, vec4(0.0, 1.0, 0.0, 0.0));
    imageStore(colorimg7, px, vec4(0.0, 1.0, 0.0, 0.0));

    vec3 view;
    if (!distantViewAt(vxDepthTexTrans, px, view)) return;
    float nativeDepth = texelFetch(depthtex1, px, 0).r;
    if (nativeOccludesLayer(nativeDepth, view)) return;

    vec3 lodWorldPos = viewToWorld(view);
    uint face = uint(clamp(round(raw1.z * 7.0), 0.0, 7.0));
    vec3 lodNormal = vec3(
        float((face >> 1u) == 2u),
        float((face >> 1u) == 0u),
        float((face >> 1u) == 1u)
    ) * (float(int(face) & 1) * 2.0 - 1.0);
    vec2 lodLight = saturate(raw1.xy);
    bool water = raw1.w > 0.5;
    vec3 surfaceColor = raw0.rgb;

    vec3 eyeRay = normalize(lodWorldPos - gbufferModelViewInverse[3].xyz);
    vec3 geoNormal = faceforward(lodNormal, eyeRay, lodNormal);
    vec3 N = geoNormal;
    float waveDetail = waterSampleFootprint(view, eyeRay, geoNormal);
    DistantLayerLight light = distantLayerLight(lodWorldPos, lodLight.y);
    vec3 T, L;
    if (water) {
        bool inside = isEyeInWater == 1;
        N = waterSurfaceNormal(lodWorldPos, geoNormal, -eyeRay, waveDetail);
        if (inside) {
            L = waterLookingOut(lodWorldPos, view, eyeRay, N, geoNormal, lodLight.y);
            T = vec3(0.0);
        } else {
            float path = distantWaterPath(vxDepthTexOpaque, px, (vec2(px) + 0.5) * texelSize(), nativeDepth, view);
            waterLookingIn(lodWorldPos, eyeRay, path, waterMedium(surfaceColor, lodLight.y), T, L);
            float F = fresnelSchlick(vec3(0.02), saturate(dot(N, -eyeRay))).r;
            vec3 unresolved = vec3(0.0);
            #ifdef SPECULAR_REFLECTIONS
                vec3 R = reflect(eyeRay, N), incoming = vec3(0.0);
                float weight = 0.0;
                #ifdef SPECULAR_SSR
                    weight = traceTranslucentSSR(view + mat3(gbufferModelView) * geoNormal * 0.04,
                        mat3(gbufferModelView) * R, incoming);
                #endif
                if (weight < 1.0) {
                    vec3 sky = translucentReflectionSky(R, true, reflectionSkyVisibility(lodLight.y),
                        vec3(1.0), weight, unresolved);
                    incoming = mix(sky, incoming, weight);
                }
                incoming = clamp(incoming, vec3(0.0), vec3(32.0));
            #else
                unresolved = vec3(1.0 - reflectionSkyVisibility(lodLight.y));
                vec3 incoming = ambientReflectionSky(geoNormal, lodLight.y);
            #endif
            composeWaterReflection(T, L, vec3(F), F * incoming, unresolved, rasterBlockLighting(lodLight.x));
            #if !defined(SPECULAR_REFLECTIONS) && defined(LUMITHOS_OVERWORLD)
                addDistantWaterGlint(light, geoNormal, N, eyeRay, L);
            #endif
        }
    } else {
        shadeDistantGlass(view, N, surfaceColor, raw0.a, lodLight, light, T, L);
    }
    vec4 layer = distantLayerRadiance(lodWorldPos, eyeRay, lodLight.y, L, T);
    if (water) {
        vec4 prev4 = imageLoad(colorimg4, px);
        imageStore(colorimg3, px, layer);
        imageStore(colorimg4, px, vec4(T, prev4.a));
    } else {
        imageStore(colorimg6, px, vec4(layer.r, T.r, 0.0, 0.0));
        imageStore(colorimg7, px, vec4(layer.g, T.g, 0.0, 0.0));
        imageStore(colorimg14, px, vec4(layer.b, T.b, 0.0, 0.0));
    }
#endif
}
