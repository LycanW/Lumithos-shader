// Iris binds the live atlas at begin. Both direct and reverse consumers
// must see this frame's level-zero emission, even on a same-size reload.
#include "/program/IrisBindings.glsl"
#include "/lib/lighting/EmitterAtlas.glsl"
layout(local_size_x = 128) in;
const ivec3 workGroups = ivec3(1, 1, 1);
void main() {
    REQUEST_MASK(gl_LocalInvocationIndex) = 0u;
    lightList.emitMacroMask[gl_LocalInvocationIndex] = 0u;
    if (gl_LocalInvocationIndex != 0u) return;
    ivec2 pixels = textureSize(lumiBlockAtlas, 0);
    bool ready = textureSize(lumiSpecAtlas, 0) == pixels && all(greaterThan(pixels,ivec2(1)));
    ivec2 size = ready ? pixels : ivec2(0);
    lightList.refreshAtlas = uint(ready);
    lightList.atlasLayout = ivec4(size,max((size + EMITTER_ATLAS_GRID - 1) / EMITTER_ATLAS_GRID,ivec2(1)));
}
