// Count coarse claims. Only a potentially overfull table needs a
// second pass to exclude false positives before the stable selection.
#include "/program/IrisBindings.glsl"
#include "/lib/lighting/EmitterOrder.glsl"
layout(local_size_x = 512) in;
#include "/lib/lighting/EmitterScan.glsl"
const ivec3 workGroups = ivec3(1, 1, 1);
void main() {
    uint lane = gl_LocalInvocationIndex;
    uint base = emitterExclusiveScan(lightList.pending[lane]);
    uint n = emitterScanTotal();
    lightList.pending[lane] = n > MAX_SCENE_LIGHTS ? 0u : base;
    if (lane != 0u) return;
    lightList.lightCount = n;
    lightList.previousClaimLimit = lightList.claimLimit;
    lightList.claimLimit = CLAIM_MASK;
}
