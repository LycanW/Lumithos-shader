// Level-zero atlas rows, limited to the current capture.
#define STAGE_EMITTER_ATLAS_BUILD
#include "/program/IrisBindings.glsl"
#include "/lib/lighting/EmitterAtlas.glsl"
layout(local_size_x = 128) in;
const ivec3 workGroups = ivec3(512, 1, 1);

void main() {
    if (lightList.refreshAtlas == 0u) return;
    ivec2 pixels = lightList.atlasLayout.xy;
    ivec2 cell = lightList.atlasLayout.zw;
    int row = int(gl_WorkGroupID.x);
    int first = 4 * int(gl_LocalInvocationIndex);
    uvec4 rowSums[4];
    uvec4 localSum = uvec4(0u);
    for (int i = 0; i < 4; ++i) {
        ivec2 lo = ivec2(first + i, row) * cell;
        ivec2 hi = min(lo + cell, pixels);
        uint macroIdx = uint((row >> 3) * 64 + ((first + i) >> 3));
        uint activeWord = REQUEST_MASK(macroIdx >> 5u);
        if ((activeWord & (1u << (macroIdx & 31u))) != 0u && all(lessThan(lo, hi))) {
            vec4 sum = sumEmissiveAtlasRect(lo, hi);
            ivec2 size = hi - lo;
            vec4 moment = sum * (EMITTER_ATLAS_SCALE / float(size.x * size.y));
            uvec4 q = uvec4(min(ceil(moment), vec4(EMITTER_ATLAS_SCALE)));
            localSum += q;
            if (q.w != 0u) {
                atomicOr(lightList.emitMacroMask[macroIdx >> 5u], 1u << (macroIdx & 31u));
            }
        }
        rowSums[i] = localSum;
    }
    uvec4 prefix = emitterAtlasExclusiveScan(localSum);
    for (int i = 0; i < 4; ++i)
        writeEmitterAtlasSum(first + i + row * EMITTER_ATLAS_GRID, rowSums[i] + prefix);
}
