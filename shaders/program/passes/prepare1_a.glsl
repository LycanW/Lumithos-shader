// Count coarse claims. Only a potentially overfull table needs a
// second pass to exclude false positives before the stable selection.
#include "/program/IrisBindings.glsl"
#include "/lib/lighting/EmitterOrder.glsl"
#include "/lib/lighting/EmitterScratch.glsl"
layout(local_size_x = 512) in;
#include "/lib/lighting/EmitterScan.glsl"
const ivec3 workGroups = ivec3(1, 1, 1);
void main() {
    uint lane = gl_LocalInvocationIndex;
    uint base = emitterExclusiveScan(lightList.pending[lane]);
    uint n = emitterScanTotal();
    COARSE_BASE(lane) = base;
    lightList.pending[lane] = 0u;
    if (lane != 0u) return;
    lightList.lightCount = n;
    SUPPORT_COUNT = 0u;
    MEASURED_COUNT = 0u;
    MASK_CURSOR = 1u;
    MASK_OVERFLOW = 0u;
    MEASURE_OVERFLOW = 0u;
    REPACK_MEASUREMENTS = 0u;
    lightList.previousClaimLimit = lightList.claimLimit;
    lightList.claimLimit = CLAIM_MASK;
}
