#include "/program/IrisBindings.glsl"
#include "/lib/history/GuideLayout.glsl"

// The lighting denoiser has finished with lightGuideImg. Composite overwrites
// it after translucency. Store depth bounds here without another frame buffer.
layout(local_size_x = 4, local_size_y = 4) in;
layout(rgba32f) uniform writeonly image2D lightGuideImg;
uniform sampler2D prevGuideTex;
shared vec2 ranges[16];

void main() {
    ivec2 res = renderRes();
    ivec2 group = ivec2(gl_WorkGroupID.xy);
    if (any(greaterThanEqual(group * 16, res))) return;
    ivec2 tile = ivec2(gl_GlobalInvocationID.xy);
    ivec2 guideOffset = prevGuideOffset(frameCounter);
    vec2 bounds = vec2(1e30, 0.0);
    for (int y = 0; y < 4; ++y) for (int x = 0; x < 4; ++x) {
        ivec2 px = tile * 4 + ivec2(x, y);
        if (any(greaterThanEqual(px, res))) continue;
        float z = texelFetch(prevGuideTex, px + guideOffset, 0).w;
        if (z > 0.0) bounds = vec2(min(bounds.x, z), max(bounds.y, z));
    }
    uint lane = gl_LocalInvocationIndex;
    ranges[lane] = bounds;
    barrier();
    vec2 parent = vec2(0.0);
    if (lane == 0u) {
        parent = ranges[0];
        for (int i = 1; i < 16; ++i)
            parent = vec2(min(parent.x, ranges[i].x), max(parent.y, ranges[i].y));
    }
    if (all(lessThan(tile * 4, res)))
        imageStore(lightGuideImg, tile, vec4(bounds, parent));
}
