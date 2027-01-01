#ifndef LUMI_VIEWPORT_GLSL
#define LUMI_VIEWPORT_GLSL

// ---- Coordinate Space & Render-Scale Helpers ----
ivec2 displayRes()       { return ivec2(viewWidth, viewHeight); }
vec2  displaySize()      { return vec2(viewWidth, viewHeight); }
vec2  displayTexelSize() { return vec2(1.0 / viewWidth, 1.0 / viewHeight); }

// scratchImg has two display-sized tiles, even when only a smaller viewport is active.
// Composite must read the air endpoint and replace it with FSR masks in the same invocation.
ivec2 scratchRightOffset() { return ivec2(displayRes().x, 0); }

uniform float renderScaleFactor;
uniform int fsrJitterPhaseCount;

ivec2 renderRes() {
    #ifdef VOXY
        return max(ivec2(displaySize() * renderScaleFactor), ivec2(1));
    #else
        return max(ivec2(floor(displaySize() * renderScaleFactor + 0.5)), ivec2(1));
    #endif
}

// Render-resolution dimensions (active bottom-left sub-rectangle of G-Buffer / deferred targets).
vec2 screenSize()       { return vec2(renderRes()); }
vec2 texelSize()        { return 1.0 / screenSize(); }
vec2 renderScaleRatio() { return screenSize() / displaySize(); }

#endif
