#ifndef LIB_RENDER_SCALE_GLSL
#define LIB_RENDER_SCALE_GLSL
#include "/lib/Resources.glsl"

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
// The FSR 3.1 presets use at most 32 phases. Reverse the binary digits
// directly. The base-3 recurrence retains the original GPU rounding.
vec2 computeTaaJitterPx(int frame) {
    #ifdef TAA_ENABLED
        int n = fsrJitterPhaseCount;
        uint k = uint((frame % n + n) % n) + 1u;
        float x = float(bitfieldReverse(k) >> 24u) * (1.0 / 256.0);
        float y = 0.0, f = 1.0;
        while (k > 0u) {
            f /= 3.0;
            y += f * float(k % 3u);
            k /= 3u;
        }
        return vec2(x, y) - 0.5;
    #else
        return vec2(0.0);
    #endif
}

void updateRenderDispatch() {
    lumiFrame.jitterPx = vec4(computeTaaJitterPx(frameCounter), computeTaaJitterPx(max(frameCounter - 1, 0)));
    lumiFrame.full8 = dispatchCommand(dispatchScale.xx, 8.0);
    lumiFrame.halfX8 = dispatchCommand(dispatchScale.yx, 8.0);
    lumiFrame.half8 = dispatchCommand(dispatchScale.yy, 8.0);
    lumiFrame.full16 = dispatchCommand(dispatchScale.xx, 16.0);
}
#endif
