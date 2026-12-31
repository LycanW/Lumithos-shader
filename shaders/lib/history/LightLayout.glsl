#ifndef LUMI_LIGHT_LAYOUT_GLSL
#define LUMI_LIGHT_LAYOUT_GLSL

// Four full-resolution tiles: slow/intermediate, fast, prepared sample, spatial result.
ivec2 workPixel(ivec2 p, int tile) {
    return p + ivec2(tile & 1, tile >> 1) * ivec2(screenSize());
}

// D2 writes view-space hit points or mirror pose digits. D4/D5 must read
// them before D5 replaces this tile with fast history at the same address.
ivec2 glossHitPixel(ivec2 p) {
    return workPixel(p, 1);
}

// Unlike the work image, the history image keeps both tracking parities.
ivec2 glossTrackingPixel(ivec2 p, int frame) {
    return workPixel(p, 2 + (frame & 1));
}

#endif
