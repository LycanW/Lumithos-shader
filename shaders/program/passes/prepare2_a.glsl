// Reserve whole distributions in stable claim order. On overflow, skip
// a distribution that cannot fit and continue. Geometry stays visible.
#include "/program/IrisBindings.glsl"
#include "/lib/lighting/EmitterScratch.glsl"
layout(local_size_x = 512) in;
#include "/lib/lighting/EmitterScan.glsl"
const ivec3 workGroups = ivec3(1, 1, 1);

uint distributionCapacity() { return MAX_EMITTER_TRIANGLES; }

void main() {
    uint first = gl_LocalInvocationIndex*8u;
    uint n = emitterCandidateCount();
    uint end = min(first+8u,n);
    uint local = 0u;
    for (uint i = first; i < end; ++i) local += emitterPartCount(lightList.shapes[i]);
    uint base = emitterExclusiveScan(local);
    uint total = emitterScanTotal();
    if (total > distributionCapacity()) {
        if (first != 0u) return;
        end = n;
    }
    for (uint i = first; i < end; ++i) {
        uint count = emitterPartCount(lightList.shapes[i]);
        if (count == 0u) continue;
        if (count > distributionCapacity()-base) {
            lightList.shapes[i] = uvec4(0u);
            lightList.lights[i].posAndPower.w = 0.0;
            lightList.lights[i].colorAndMeta = vec4(0);
            continue;
        }
        lightList.shapes[i].y = base;
        base += count;
    }
    if (first == 0u) lightList.triCount = total > distributionCapacity() ? base : total;
}
