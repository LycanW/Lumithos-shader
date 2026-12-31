
// Assign a compact range to each claim bucket and publish the atlas refresh decision.
#include "/lib/EmitterAtlas.glsl"
#include "/lib/EmitterOrder.glsl"

layout(local_size_x = 512) in;
#include "/lib/EmitterScan.glsl"
const ivec3 workGroups = ivec3(1, 1, 1);

void main() {
    uint lane = gl_LocalInvocationIndex;
    uint base = emitterExclusiveScan(lightList.pending[lane]);
    lightList.pending[lane] = base;
    if (lane != 0u) return;
    lightList.lightCount = emitterScanTotal();
    lightList.previousClaimLimit = lightList.claimLimit;
    lightList.claimLimit = CLAIM_MASK;

    ivec2 pixels = textureSize(lumiBlockAtlas, 0);
    bool ready = all(equal(textureSize(lumiSpecAtlas, 0), pixels))
              && all(greaterThan(pixels, ivec2(1)));
    ivec2 size = ready ? pixels : ivec2(0);
    bool rebuild = ready && (any(notEqual(size, lightList.atlasLayout.xy))
                             || (uint(frameCounter) & 31u) == 0u);
    if (rebuild) {
        for (int i = 0; i < 128; ++i) lightList.emitMacroMask[i] = 0u;
    }
    lightList.refreshAtlas = uint(rebuild);
    lightList.atlasLayout = ivec4(size, max((size + EMITTER_ATLAS_GRID - 1) / EMITTER_ATLAS_GRID, ivec2(1)));
}
