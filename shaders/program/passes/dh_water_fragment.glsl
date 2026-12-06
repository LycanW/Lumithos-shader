#include "/lib/DistantSurface.glsl"
#include "/lib/DistantBlockLight.glsl"
#include "/lib/WaterSurface.glsl"
#include "/lib/WaterFog.glsl"

in vec3 lodWorldPos;
in vec4 lodColor;
in vec2 lodLight;
flat in vec3 lodNormal;
flat in int lodMaterial;
/* RENDERTARGETS: 3,4,6,7 */
layout(location = 0) out vec4 waterRadianceOut;
layout(location = 1) out vec4 waterTransmitOut;
layout(location = 2) out vec4 otherRadianceOut;
layout(location = 3) out vec4 otherTransmitOut;

void main() {
    float waveDetail;
    vec3 waveSurface = waterSamplePosition(lodWorldPos, waveDetail);
    ivec2 px = ivec2(gl_FragCoord.xy);
    if (any(greaterThanEqual(px, renderRes()))) discard;
    bool water = lodMaterial == DH_BLOCK_WATER;
    // The atlas helper takes UV derivatives; sample before the native depth cut.
    // Water uses the same untextured biome tint as the near water volume.
    vec3 surfaceColor = water ? lodColor.rgb : distantSurfaceColor(lodColor.rgb);
    vec3 view = (gbufferModelView * vec4(lodWorldPos, 1.0)).xyz;
    float nativeDepth = texelFetch(depthtex1, px, 0).r;
    if (nativeDepth < 0.999999 && linearizeDepth(nativeDepth) <= -view.z) discard;
    vec3 eyeRay = normalize(lodWorldPos - gbufferModelViewInverse[3].xyz);
    vec3 geoNormal = faceforward(lodNormal, eyeRay, lodNormal);
    vec3 N = geoNormal;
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
        N = waterSurfaceNormal(waveSurface, geoNormal, -eyeRay, waveDetail);
        if (inside) {
            L = waterLookingOut(lodWorldPos, view, eyeRay, N, geoNormal, false, px);
            T = vec3(0.0);
        } else {
            float path = -1.0;
            float dist = length(view);
            vec3 bottom;
            if (nativeDepth < 0.999999) {
                bottom = screenToView(vec3(gl_FragCoord.xy * texelSize(), nativeDepth));
                path = max(length(bottom) - dist, 0.0);
            } else if (distantViewAt(dhDepthTex1, px, bottom)) {
                path = max(length(bottom) - dist, 0.0);
            }
            waterLookingIn(lodWorldPos, eyeRay, path, waterMedium(surfaceColor, lodLight.y), T, L);
            float F = fresnelSchlick(vec3(0.02), saturate(dot(N, -eyeRay))).r;
            T *= 1.0 - F;
            L *= 1.0 - F;
            #ifdef SPECULAR_REFLECTIONS
                vec3 R = reflect(eyeRay, N), incoming = vec3(0.0);
                float weight = 0.0;
                #ifdef SPECULAR_SSR
                    weight = traceTranslucentSSR(view + mat3(gbufferModelView) * geoNormal * 0.04,
                        mat3(gbufferModelView) * R, false, incoming);
                #endif
                if (weight < 1.0) incoming = mix(waterReflectionSky(R), incoming, weight);
                L += F * clamp(incoming, vec3(0.0), vec3(32.0));
            #else
                L += F * evalSky(geoNormal, false) * (0.15 + 0.85 * lodLight.y);
            #endif
            #if !defined(SPECULAR_REFLECTIONS) || !defined(LUMITHOS_OVERWORLD)
                if (dot(geoNormal, lightDir) > 0.0 && dot(N, lightDir) > 0.0)
                    L += direct * vis * translucentSunGlint(N, -eyeRay, lightDir, vec3(0.02), 0.018, true);
            #endif
        }
    } else {
        float coverage = saturate(lodColor.a);
        T = (1.0 - coverage) * evalGlassTransmittance(surfaceColor, coverage);
        L = coverage * srgbToLinear(surfaceColor) * (rasterSkyLighting(N, lodLight.y)
          + rasterBlockLighting(distantBlockLightAt(lodWorldPos, N, lodLight.x))
          + INV_PI * max(dot(N, lightDir), 0.0) * direct * vis);
        if (isEyeInWater == 1) immerseWaterLayer(view, T, L);
    }
    if (isEyeInWater == 0) {
        vec3 airT, airL;
        evalAerialPerspective(lodWorldPos, eyeRay, lodLight.y, airT, airL);
        L = L * airT + airL * (1.0 - T);
        #if defined(TERRAIN_FOG) && DEBUG_VIEW == 0
            vec4 fog = translucentTerrainFog(water, eyeRay, view, length(view));
            L = L * fog.a + fog.rgb * (1.0 - T);
        #endif
    }
    // Only the coarse fluid can be replaced by native water. Keep glass on the
    // ordinary translucent layer even where it overlaps either water mesh.
    vec4 layer = vec4(L, saturate(1.0 - luma(T)));
    waterRadianceOut = water ? layer : vec4(0.0);
    waterTransmitOut = water ? vec4(T, 1.0) : vec4(1.0);
    otherRadianceOut = water ? vec4(0.0) : layer;
    otherTransmitOut = water ? vec4(1.0) : vec4(T, 1.0);
}
