#ifndef LIB_EMITTER_SCRATCH_GLSL
#define LIB_EMITTER_SCRATCH_GLSL
#include "/lib/lighting/EmitterStorage.glsl"

#define LUMI_SCRATCH_LIGHT_MEASUREMENTS
#include "/lib/scene/SceneScratch.glsl"

#define MEASURED_PRIM(i) emitScratch.records[i]
#define MEASURED_FACE(i,f) emitScratch.records[PRIM_END + 6u*(i) + (f)].x

uint emitterPartCount(uvec4 shape) {
    return (shape.x & EMITTER_CUBE) == 0u ? shape.x & 0x00ffffffu : 0u;
}
#endif
