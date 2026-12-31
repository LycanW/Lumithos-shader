#define WRITE_WATER_BEAMS
#define UPDATE_WATER_HEIGHT
#include "/program/IrisBindings.glsl"
#include "/lib/core/Math.glsl"
#include "/lib/translucency/WaterBeamField.glsl"
#include "/lib/translucency/Water.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
const ivec3 workGroups = ivec3(48, 48, 1);

#if defined(WATER_CAUSTICS) && defined(LUMITHOS_OVERWORLD)
void depositWaterFlux(ivec2 cell, int layer, float weight) {
    if (all(greaterThanEqual(cell, ivec2(0))) && all(lessThan(cell, ivec2(160))))
        atomicAdd(WATER_FLUX(cell, layer), int(round(weight * (0.25 * waterFluxUnit))));
}
#endif

void main() {
    #if defined(WATER_CAUSTICS) && defined(LUMITHOS_OVERWORLD)
        ivec2 sampleID = ivec2(gl_GlobalInvocationID.xy);
        float top = waterColumnHeight(sampleID / 6);
        // Publish each column once, including dry cells, before any early exit.
        if (all(equal(sampleID % 6, ivec2(0))))
            imageStore(exposureImg, waterHeightOrigin + sampleID / 6, vec4(top));
        vec3 lightDir = getShadowLightDir();
        if (top == noWaterHeight || lightDir.y <= 0.0) return;
        // Four equal-flux rays per receiver texel on a world-locked lattice.
        // Splat forwards: multiple rays at a fold add instead of selecting
        // one inverse solution or clamping a singular area derivative.
        vec2 xz = (vec2(sampleID) + 0.5) / 6.0 - 32.0;
        vec3 entry = vec3(xz.x - cameraPositionFract.x, top, xz.y - cameraPositionFract.z);
        vec3 normal = evalWaterNormal(waterWorldPosition(entry), vec3(0, 1, 0), 1.0);
        vec3 ray = refract(-lightDir, normal, 1.0 / WATER_IOR);
        vec3 flatRay = refract(-lightDir, vec3(0, 1, 0), 1.0 / WATER_IOR);
        vec2 spread = ray.xz / max(-ray.y, 0.01) - flatRay.xz / -flatRay.y;
        for (int layer = 0; layer < waterFluxLayers; ++layer) {
            float depth = 0.375 * float(layer * layer);
            vec2 q = (xz + spread * depth) * waterBeamScale + 79.5;
            ivec2 cell = ivec2(floor(q));
            vec2 f = fract(q);
            vec4 weights = bilinearWeights(f);
            depositWaterFlux(cell, layer, weights.x);
            depositWaterFlux(cell + ivec2(1, 0), layer, weights.y);
            depositWaterFlux(cell + ivec2(0, 1), layer, weights.z);
            depositWaterFlux(cell + 1, layer, weights.w);
        }
    #endif
}
