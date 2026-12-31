#define WRITE_WATER_BEAMS
#include "/program/IrisBindings.glsl"
#include "/lib/translucency/WaterBeamField.glsl"
layout(local_size_x = 8, local_size_y = 8) in;
const ivec3 workGroups = ivec3(20, 20, 9);
#ifdef WATER_CAUSTICS
layout(r32f) uniform writeonly image3D waterFluxImg;
#endif
void main() {
    #ifdef WATER_CAUSTICS
    // Convert only after all prepare6 workgroups have finished their atomic deposits.
    ivec3 p = ivec3(gl_GlobalInvocationID.xyz);
    imageStore(waterFluxImg, p, vec4(float(WATER_FLUX(p.xy, p.z)) / waterFluxUnit));
    #endif
}
