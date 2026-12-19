
// Refresh the atlas dimensions before building its material-light integral.
#include "/lib/EmitterAtlas.glsl"

layout(local_size_x = 1) in;
const ivec3 workGroups = ivec3(1, 1, 1);

void main() {
    ivec2 pixels = textureSize(colortex14, 0);
    bool ready = all(equal(textureSize(colortex15, 0), pixels))
              && all(greaterThan(pixels, ivec2(1)));
    ivec2 size = ready ? pixels : ivec2(0);
    bool rebuild = ready && (any(notEqual(size, lightList.atlasLayout.xy))
                             || (uint(frameCounter) & 31u) == 0u);
    if (rebuild) {
        for (int i = 0; i < 128; ++i) lightList.emitMacroMask[i] = 0u;
    }
    lightList.buildGroups = uvec4(rebuild ? 512u : 0u, 1u, 1u, 0u);
    lightList.atlasLayout = ivec4(size, max((size + EMITTER_ATLAS_GRID - 1) / EMITTER_ATLAS_GRID, ivec2(1)));
}
