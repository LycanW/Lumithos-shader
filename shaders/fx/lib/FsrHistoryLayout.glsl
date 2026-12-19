#ifndef FX_LIB_FSR_HISTORY_LAYOUT_GLSL
#define FX_LIB_FSR_HISTORY_LAYOUT_GLSL

// taaHistImg, 2 x 4 display tiles. Denoising borrows only the current
// history side. The previous side stays intact until its last composite read.
// Left column: masks, two luma histories and state. Right: pyramid/RCAS,
// two full-size HDR histories and either the second state or sparse locks.
ivec2 fsr3HistTileOff(int side, ivec2 dRes) { return ivec2(dRes.x, (1 + side) * dRes.y); }
ivec2 fsr3RcasTileOff(ivec2 dRes) { return ivec2(dRes.x, 0); }
ivec2 fsr3LumaHistTileOff(int side, ivec2 rRes) { return ivec2(0, (1 + side) * rRes.y); }

#if defined(TAA_ENABLED) && RENDER_SCALE > 0
    // All upscale presets fit five render-height bands in four display
    // heights. Keep the sparse scatter target clear between Cd and Cb.
    #define FSR_SEPARATE_LOCKS
    ivec2 fsr3NewLocksTileOff(ivec2 dRes) { return ivec2(dRes.x, 3 * dRes.y); }
#endif
ivec2 fsr3StateTileOff(int side, ivec2 rRes) {
    #ifdef FSR_SEPARATE_LOCKS
        return ivec2(0, (3 + side) * rRes.y);
    #else
        return ivec2(side * rRes.x, 3 * rRes.y);
    #endif
}

#endif
