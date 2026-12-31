#ifndef LIB_EMITTER_SCAN_GLSL
#define LIB_EMITTER_SCAN_GLSL

shared uint emitterPrefix[gl_WorkGroupSize.x];

uint emitterExclusiveScan(uint count) {
    uint lane = gl_LocalInvocationIndex;
    emitterPrefix[lane] = count;
    barrier();
    for (uint step = 1u; step < gl_WorkGroupSize.x; step <<= 1u) {
        uint prior = lane >= step ? emitterPrefix[lane - step] : 0u;
        barrier();
        emitterPrefix[lane] += prior;
        barrier();
    }
    return emitterPrefix[lane] - count;
}

uint emitterScanTotal() {
    return emitterPrefix[gl_WorkGroupSize.x - 1u];
}

#endif
