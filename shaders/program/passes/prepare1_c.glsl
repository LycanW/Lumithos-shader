#include "/program/IrisBindings.glsl"
#include "/lib/lighting/EmitterOrder.glsl"
layout(local_size_x = 512) in;
#include "/lib/lighting/EmitterScan.glsl"
const ivec3 workGroups = ivec3(1, 1, 1);

void main() {
    if (lightList.lightCount <= MAX_SCENE_LIGHTS) return;
    uint lane = gl_LocalInvocationIndex;
    uint base = emitterExclusiveScan(lightList.pending[lane]);
    lightList.pending[lane] = base;
    if (lane == 0u) lightList.lightCount = emitterScanTotal();
}
