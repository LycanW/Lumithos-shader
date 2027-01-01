#include "/program/IrisBindings.glsl"
#include "/lib/lighting/EmitterOrder.glsl"
#include "/lib/lighting/EmitterScratch.glsl"
layout(local_size_x = 512) in;
#include "/lib/lighting/EmitterScan.glsl"
const ivec3 workGroups = ivec3(1, 1, 1);

void main() {
    uint lane = gl_LocalInvocationIndex;
    bool filterClaims = lightList.lightCount > MAX_SCENE_LIGHTS;
    uint base = emitterExclusiveScan(lightList.pending[lane]);
    lightList.pending[lane] = base;
    if (lane != 0u) return;
    COARSE_COUNT = lightList.lightCount;
    if (filterClaims) lightList.lightCount = emitterScanTotal();
    // This is a global pool, not a per-cell limit. When a world with
    // more records than scratch can hold competes for 4096 light slots,
    // rebuild only that stable prefix into the now empty arena.
    if (MEASURED_COUNT > MOMENT_CAPACITY || MASK_OVERFLOW != 0u) {
        REPACK_MEASUREMENTS = 1u;
        SUPPORT_COUNT = 0u;
        MEASURED_COUNT = 0u;
        MASK_CURSOR = 1u;
        MASK_OVERFLOW = 0u;
        MEASURE_OVERFLOW = 0u;
    }
}
