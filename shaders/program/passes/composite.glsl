layout(local_size_x = 8, local_size_y = 8) in;
#include "/program/IrisBindings.glsl"

#if DEBUG_VIEW == 5 || DEBUG_VIEW == 6
    #define LUMI_FSR_PREPARE_DEBUG_OUTPUT
#endif
#include "/lib/upscale/FSR3.glsl"
#include "/lib/translucency/SceneComposition.glsl"
#include "/lib/upscale/PrepareFsrInputs.glsl"

void main() {
    ivec2 px = ivec2(gl_GlobalInvocationID.xy);
    ivec2 rRes = renderRes();
    if (any(greaterThanEqual(px, rRes))) return;

    CompositeSurface surface = readCompositeSurface(px);
    ResolvedScene scene = resolveSceneColor(px, surface);
    prepareFsrInputs(px, rRes, surface, scene);
}
