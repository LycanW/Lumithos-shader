layout(local_size_x = 8, local_size_y = 8) in;
#include "/program/IrisBindings.glsl"

#if DEBUG_VIEW == 5 || DEBUG_VIEW == 6
    #define LUMI_FSR_PREPARE_DEBUG_OUTPUT
#endif
#include "/lib/upscale/PrepareFsrInputs.glsl"

void main() {
    prepareFsrInputs();
}
