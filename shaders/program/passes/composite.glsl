layout(local_size_x = 8, local_size_y = 8) in;
#include "/lib/SurfaceCachePublish.glsl"

#if DEBUG_VIEW == 5 || DEBUG_VIEW == 6
    #define LUMI_FSR_PREPARE_DEBUG_OUTPUT
#endif
#include "/fx/program/passes/PrepareFsrInputs.glsl"

void main() {
    uint lanes = gl_NumWorkGroups.x * gl_NumWorkGroups.y * gl_WorkGroupSize.x * gl_WorkGroupSize.y;
    for (uint slot = scInvocationIndex(); slot < SC_TOTAL_SLOTS; slot += lanes) scResolveRequest(slot);

    prepareFsrInputs();
}
