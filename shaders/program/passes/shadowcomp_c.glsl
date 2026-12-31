// Check only compact cube slots against the new integral. Exact extension
// and Track 2 sources are published afterwards by shadowcomp1.
#define STAGE_VOXEL_GRID_WRITE
#include "/program/IrisBindings.glsl"
#include "/lib/lighting/EmitterPublication.glsl"
layout(local_size_x = 128) in;
const ivec3 workGroups = ivec3(9600,1,1);

void main() {
    uint group = gl_GlobalInvocationID.x;
    uint mask = CUBE_CLAIM(group >> 5u)[(group >> 4u) & 1u];
    mask = (mask >> ((group * 2u) & 31u)) & 3u;
    if (mask == 0u) return;
    ivec2 size = lightList.atlasLayout.xy;
    if (size.x == 0) return;
    while (mask != 0u) {
        uint slot = group * 2u + uint(findLSB(mask));
        mask &= mask - 1u;
        for (uint side = 0u; side < 6u; ++side) {
            uint face = readSurfaceFace(slot,side);
            if (face != 0u && cubeAtlasMayEmit(face,size)) {
                registerEmissiveVoxel(slot);
                break;
            }
        }
    }
}
