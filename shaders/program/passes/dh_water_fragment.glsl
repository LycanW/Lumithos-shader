#define LUMI_TRACE_ENTITIES
#define LUMI_VISIBLE_SKY
#include "/program/IrisBindings.glsl"
#include "/lib/surface/GGX.glsl"
#include "/lib/compat/DistantSurface.glsl"
#include "/lib/compat/DistantBlockLight.glsl"
#include "/lib/translucency/WaterSurface.glsl"
#include "/lib/sampling/SpecularTrace.glsl"
#include "/lib/environment/MirrorSky.glsl"
#include "/lib/translucency/TranslucentSSR.glsl"
#include "/lib/compat/DistantTranslucent.glsl"

in vec3 lodWorldPos;
in vec4 lodColor;
in vec2 lodLight;
flat in vec3 lodNormal;
flat in int lodMaterial;
/* RENDERTARGETS: 3,4,6,7,14 */
layout(location = 0) out vec4 waterRadianceOut;
layout(location = 1) out vec4 waterTransmitOut;
layout(location = 2) out vec4 layerR;
layout(location = 3) out vec4 layerG;
layout(location = 4) out vec4 layerB;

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
    if (nativeOccludesLayer(nativeDepth, view)) discard;
    vec3 eyeRay = normalize(lodWorldPos - gbufferModelViewInverse[3].xyz);
    vec3 geoNormal = faceforward(lodNormal, eyeRay, lodNormal);
    vec3 N = geoNormal;
    DistantLayerLight light = distantLayerLight(lodWorldPos, lodLight.y);
    vec3 T = vec3(1.0), L = vec3(0.0);
    if (water) {
        bool inside = isEyeInWater == 1;
        N = waterSurfaceNormal(waveSurface, geoNormal, -eyeRay, waveDetail);
        bool traceWaterRays = inside;
        float F = 0.0;
        vec3 unresolved = vec3(0.0);
        vec3 reflected = vec3(0.0);
        WaterMedium insideMedium;
        if (inside) {
            insideMedium = cameraWaterMedium();
            F = evalSnellInternalFresnel(saturate(dot(-eyeRay, N)));
        } else {
            float path = distantWaterPath(dhDepthTex1, px, gl_FragCoord.xy * texelSize(), nativeDepth, view);
            waterLookingIn(lodWorldPos, eyeRay, path, waterMedium(surfaceColor, lodLight.y), T, L);
            F = fresnelSchlick(vec3(0.02), saturate(dot(N, -eyeRay))).r;
            #ifdef SPECULAR_REFLECTIONS
                traceWaterRays = true;
            #else
                unresolved = vec3(1.0 - reflectionSkyVisibility(lodLight.y));
                reflected = F * ambientReflectionSky(geoNormal, lodLight.y);
                #ifdef LUMITHOS_OVERWORLD
                    addDistantWaterGlint(light, geoNormal, N, eyeRay, reflected);
                #endif
            #endif
        }
        if (traceWaterRays) {
            // Single shared ray-trace loop avoids double-inlining SSR and sky evaluation for inside/outside water.
            int rayCount = inside ? (F < 1.0 ? 2 : 1) : 1;
            vec3 boundary = vec3(0.0);
            for (int i = min(frameCounter, 0); i < rayCount; ++i) {
                bool submergedRay = inside && (i == 0);
                vec3 dir = (!inside || submergedRay) ? reflect(eyeRay, N) : refract(eyeRay, N, WATER_IOR);
                vec3 side = (!inside || submergedRay) ? geoNormal : -geoNormal;
                vec3 startView = inside
                    ? (gbufferModelView * vec4(lodWorldPos + 0.04 * side, 1.0)).xyz
                    : (view + mat3(gbufferModelView) * geoNormal * 0.04);
                vec3 screenCol = vec3(0.0);
                float weight = 0.0, screenDist = 0.0;
                #if defined(SPECULAR_REFLECTIONS) && defined(SPECULAR_SSR)
                    weight = traceTranslucentSSR(startView, mat3(gbufferModelView) * dir, screenCol, screenDist);
                #else
                    if (inside) {
                        vec2 hitUV;
                        if (waterBoundaryReceiver(startView, dir, -side, 12.0, hitUV, screenDist)) {
                            screenCol = texelFetch(colortex0, ivec2(hitUV * screenSize()), 0).rgb;
                            weight = 1.0;
                        }
                    }
                #endif
                if (submergedRay && weight > 0.0) screenCol = immersedRayColor(screenCol, lodWorldPos, dir, screenDist, insideMedium);
                vec3 rayCol = screenCol;
                if (weight < 1.0) {
                    vec3 local = submergedRay
                        ? immersedRayColor(vec3(0.0), lodWorldPos, dir, deepWaterDistance, insideMedium)
                        : translucentReflectionSky(dir, true, reflectionSkyVisibility(lodLight.y),
                            vec3(1.0), weight, unresolved);
                    rayCol = mix(local, screenCol, weight);
                }
                boundary = (i == 0) ? rayCol : mix(rayCol, boundary, F);
            }
            if (inside) {
                vec3 eye = gbufferModelViewInverse[3].xyz;
                float depth = geoNormal.y < -0.5 ? max(lodWorldPos.y - eye.y, 0.0) : 0.0;
                vec3 wT, wL;
                waterSegment(eye, eyeRay, length(view), depth, insideMedium, wT, wL);
                L = boundary * wT + wL;
                T = vec3(0.0);
            } else {
                reflected = F * clamp(boundary, vec3(0.0), vec3(32.0));
            }
        }
        if (!inside) composeWaterReflection(T, L, vec3(F), reflected, unresolved, rasterBlockLighting(lodLight.x));
    } else {
        vec2 glassLight = vec2(distantBlockLightAt(lodWorldPos, N, lodLight.x), lodLight.y);
        shadeDistantGlass(view, N, surfaceColor, lodColor.a, glassLight, light, T, L);
    }
    // Only the coarse fluid can be replaced by native water. Keep glass on the
    // ordinary translucent layer even where it overlaps either water mesh.
    vec4 layer = distantLayerRadiance(lodWorldPos, eyeRay, lodLight.y, L, T);
    waterRadianceOut = water ? layer : vec4(0.0);
    waterTransmitOut = water ? vec4(T, 1.0) : vec4(1.0);
    writeLayerRGB(water ? vec3(0.0) : layer.rgb, water ? vec3(1.0) : T, layerR, layerG, layerB);
}
