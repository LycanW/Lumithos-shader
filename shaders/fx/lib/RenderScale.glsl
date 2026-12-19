#ifndef LIB_RENDER_SCALE_GLSL
#define LIB_RENDER_SCALE_GLSL
#include "/fx/lib/FrameControl.glsl"

#if defined(TAA_ENABLED) && RENDER_SCALE == 1
const vec2 dispatchScale = vec2(0.7693, 0.3847);
#elif defined(TAA_ENABLED) && RENDER_SCALE == 2
const vec2 dispatchScale = vec2(0.6668, 0.3334);
#elif defined(TAA_ENABLED) && RENDER_SCALE == 3
const vec2 dispatchScale = vec2(0.5883, 0.2942);
#elif defined(TAA_ENABLED) && RENDER_SCALE == 4
const vec2 dispatchScale = vec2(0.5001, 0.2501);
#else
const vec2 dispatchScale = vec2(1.0, 0.5);
#endif

uvec4 dispatchCommand(vec2 scale, float localSize) {
    return uvec4(uvec2(ceil(ceil(displaySize() * scale) / localSize)), 1u, 0u);
}
void updateRenderDispatch() {
    lumiFrame.full8 = dispatchCommand(dispatchScale.xx, 8.0);
    lumiFrame.halfX8 = dispatchCommand(dispatchScale.yx, 8.0);
    lumiFrame.half8 = dispatchCommand(dispatchScale.yy, 8.0);
    lumiFrame.full16 = dispatchCommand(dispatchScale.xx, 16.0);
}
#endif
