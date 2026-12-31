#include "/program/IrisBindings.glsl"
#include "/lib/environment/IntegrateAir.glsl"

layout(local_size_x = 8, local_size_y = 8) in;

// Terrain density and cloud composition are final. Lighting scratch is free
// until display reconstruction, including the former cloud routing tile.
void main() {
    #ifdef LUMI_AIR_PATH
        ivec2 px = ivec2(gl_GlobalInvocationID.xy);
        if (any(greaterThanEqual(px, renderRes())) || isEyeInWater != 0) return;
        storeAirPath(px);
    #endif
}
