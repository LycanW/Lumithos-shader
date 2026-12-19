#define STAGE_COMPUTE
#include "/lib/WaterSurface.glsl"

// Voxy renders its translucent pass during opaque G-Buffer generation, before
// deferred lighting and the Hi-Z depth pyramid exist. voxy_translucent.glsl stages
// the nearest translucent surface into colortex6/7; this pass consumes and shades it
// right before native translucency so Voxy water/glass matches DH/native quality.
layout(local_size_x = 8, local_size_y = 8) in;
layout(rgba16f) uniform writeonly image2D colorimg3;
layout(rgba16f) uniform image2D colorimg4;
layout(rgba16f) uniform image2D colorimg6;
layout(rgba16f) uniform image2D colorimg7;

void main() {
    ivec2 px = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(px, renderRes()))) return;
#ifdef VOXY
    vec4 raw0 = imageLoad(colorimg6, px);
    if (raw0.a <= 0.0) return;
    vec4 raw1 = imageLoad(colorimg7, px);
    imageStore(colorimg6, px, vec4(0.0));
    imageStore(colorimg7, px, vec4(1.0));

    vec3 view;
    if (!distantViewAt(vxDepthTexTrans, px, view)) return;
    float nativeDepth = texelFetch(depthtex1, px, 0).r;
    if (nativeDepth < 0.999999 && linearizeDepth(nativeDepth) <= -view.z) return;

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
    vec3 lightDir = getShadowLightDir();
    vec3 direct = getDirectLightColor();
    #ifdef LUMITHOS_END
        vec3 vis = vec3(1.0);
    #else
        vec3 vis = vec3(smoothstep(0.42, 0.94, lodLight.y));
    #endif
    #if defined(VOLUMETRIC_CLOUDS) && defined(CLOUD_SHADOWS)
        vis *= evalCloudShadow(lodWorldPos, lightDir);
    #endif
    vec3 T, L;
    if (water) {
        bool inside = isEyeInWater == 1;
        N = waterSurfaceNormal(lodWorldPos, geoNormal, -eyeRay, waveDetail);
        if (inside) {
            L = waterLookingOut(lodWorldPos, view, eyeRay, N, geoNormal, lodLight.y);
            T = vec3(0.0);
        } else {
            float path = -1.0;
            float dist = length(view);
            vec3 bottom;
            if (nativeDepth < 0.999999) {
                bottom = screenToView(vec3((vec2(px) + 0.5) * texelSize(), nativeDepth));
                path = max(length(bottom) - dist, 0.0);
            } else if (distantViewAt(vxDepthTexOpaque, px, bottom)) {
                path = max(length(bottom) - dist, 0.0);
            }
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
                if (dot(geoNormal, lightDir) > 0.0 && dot(N, lightDir) > 0.0)
                    L += direct * vis * translucentSunGlint(N, -eyeRay, lightDir, vec3(0.02), 0.018, true);
            #endif
        }
    } else {
        float coverage = saturate(raw0.a);
        T = (1.0 - coverage) * evalGlassTransmittance(surfaceColor, coverage);
        L = coverage * srgbToLinear(surfaceColor) * (rasterSkyLighting(N, lodLight.y)
          + rasterBlockLighting(lodLight.x)
          + INV_PI * max(dot(N, lightDir), 0.0) * direct * vis);
        if (isEyeInWater == 1) immerseWaterLayer(view, T, L);
    }
    if (isEyeInWater == 0) {
        vec3 airT, airL;
        evalAerialPerspective(lodWorldPos, eyeRay, lodLight.y, airT, airL);
        L = L * airT + airL * (1.0 - T);
    }
    vec4 layer = vec4(L, saturate(1.0 - luma(T)));
    if (water) {
        vec4 prev4 = imageLoad(colorimg4, px);
        imageStore(colorimg3, px, layer);
        imageStore(colorimg4, px, vec4(T, prev4.a));
    } else {
        imageStore(colorimg6, px, layer);
        imageStore(colorimg7, px, vec4(T, 1.0));
    }
#endif
}
