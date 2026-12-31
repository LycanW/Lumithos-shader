
// Finish the integral with a column-wise scan.
#define STAGE_EMITTER_ATLAS_BUILD
#include "/program/IrisBindings.glsl"
#include "/lib/lighting/EmitterAtlas.glsl"

layout(local_size_x = 128) in;
const ivec3 workGroups = ivec3(512, 1, 1);

void main() {
    if (lightList.refreshAtlas == 0u) return;
    int column = int(gl_WorkGroupID.x);
    int first = 4 * int(gl_LocalInvocationIndex);
    uvec4 rowSums[4];
    uvec4 localSum = uvec4(0u);
    for (int i = 0; i < 4; ++i) {
        localSum += readEmitterAtlasSum(column + (first + i) * EMITTER_ATLAS_GRID);
        rowSums[i] = localSum;
    }
    uvec4 prefix = emitterAtlasExclusiveScan(localSum);
    for (int i = 0; i < 4; ++i)
        writeEmitterAtlasSum(column + (first + i) * EMITTER_ATLAS_GRID, rowSums[i] + prefix);
}
