
// Pass: Dedicated Lightweight 1-SPP Direct Light NEE (RIS + Stained-Glass Visibility Ray)
// Separated from deferred.csh to eliminate GRF register spilling on Xe-HPG; early-outs in ~0.00ms when no lights!
#include "/lib/EmitterSampling.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
#include "/lib/DiffuseReceiver.glsl"

layout(rgba16f) uniform image2D colorimg3;

void main() {
    if (lightList.lightCount == 0u) return;

    ivec2 bnPx = ivec2(gl_GlobalInvocationID.xy);
    ivec2 px = diffusePixel(bnPx);
    ivec2 res = ivec2(screenSize());
    if (any(greaterThanEqual(px, res))) return;
    int bnSeq = diffuseNoiseIndex();
    vec3 viewPos, worldPos, geoNormal, shadeNormal;
    if (!loadDiffuseReceiver(px, viewPos, worldPos, geoNormal, shadeNormal)) return;
    if (rasterDiffuseWeights(worldPos).y >= 1.0) return;
    vec3 rayOrig = diffuseRayOrigin(viewPos, worldPos, geoNormal);

    vec3 neeDir = vec3(0.0, 1.0, 0.0);
    vec2 lightRandom = sampleBlueNoiseRG(bnPx + ivec2(0, 64), bnSeq);
    // Use a separate blue-noise sequence for the point on the chosen emitter.
    vec2 surfaceRandom = sampleBlueNoiseRG(bnPx + ivec2(47, 29), bnSeq + 137);
    vec3 neeRad = sampleDirectLightsNEE(rayOrig, shadeNormal, 16, lightRandom, surfaceRandom, neeDir);
    if (any(isnan(neeRad)) || any(isinf(neeRad)) || maxOf(neeRad) <= 1e-5) return;

    vec4 prev = imageLoad(colorimg3, px);
    imageStore(colorimg3, px, vec4(min(prev.rgb + min(neeRad, vec3(16.0)), vec3(24.0)), prev.a));
}
