#version 430 compatibility

// Integrate LabPBR emission over each row of the block atlas.
#define STAGE_EMITTER_ATLAS_BUILD
#include "/lib/EmitterAtlas.glsl"

layout(local_size_x = 128) in;
const ivec3 workGroups = ivec3(512, 1, 1);

void main() {
    ivec2 pixels = emitterAtlas.atlasLayout.xy;
    ivec2 cell = emitterAtlas.atlasLayout.zw;
    int row = int(gl_WorkGroupID.x);
    int first = 4 * int(gl_LocalInvocationIndex);
    uvec4 rowSums[4];
    uvec4 localSum = uvec4(0u);
    for (int i = 0; i < 4; ++i) {
        ivec2 lo = ivec2(first + i, row) * cell;
        ivec2 hi = min(lo + cell, pixels);
        if (all(lessThan(lo, hi))) {
            vec4 sum = vec4(0.0);
            for (int y = lo.y; y < hi.y; ++y)
                for (int x = lo.x; x < hi.x; ++x)
                    sum += emissiveAtlasTexel(ivec2(x, y));
            ivec2 size = hi - lo;
            vec4 moment = sum * (EMITTER_ATLAS_SCALE / float(size.x * size.y));
            localSum += uvec4(min(ceil(moment), vec4(EMITTER_ATLAS_SCALE)));
        }
        rowSums[i] = localSum;
    }
    uvec4 prefix = emitterAtlasExclusiveScan(localSum);
    for (int i = 0; i < 4; ++i)
        emitterAtlas.sums[first + i + row * EMITTER_ATLAS_GRID] = rowSums[i] + prefix;
}
