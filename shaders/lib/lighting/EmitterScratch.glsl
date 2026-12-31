#ifndef LIB_EMITTER_SCRATCH_GLSL
#define LIB_EMITTER_SCRATCH_GLSL
#include "/lib/lighting/EmitterStorage.glsl"

// Binding 9 is free after publication until prepare2_d. One temporary
// flux/link per actual source and one per potential face of each light.
// PRIM_END + 6 * MAX_SCENE_LIGHTS fits in TOTAL_VOXELS.
layout(std430,binding = 9) restrict buffer EmissionScratch {
    uvec2 records[];
} emitScratch;
#define MEASURED_PRIM(i) emitScratch.records[i]
#define MEASURED_FACE(i,f) emitScratch.records[PRIM_END + 6u*(i) + (f)].x

uint emitterPartCount(uvec4 shape) {
    return (shape.x & EMITTER_CUBE) == 0u ? shape.x & 0x00ffffffu : 0u;
}
#endif
