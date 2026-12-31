#ifndef LUMI_GUIDE_LAYOUT_GLSL
#define LUMI_GUIDE_LAYOUT_GLSL

// Ping-pong tile offset for prevGuideImg (2x1 tiles at renderRes).
ivec2 prevGuideOffset(int frame) {
    return ivec2((frame & 1) * renderRes().x, 0);
}

#endif
