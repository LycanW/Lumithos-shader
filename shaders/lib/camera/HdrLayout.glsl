#ifndef LUMI_HDR_LAYOUT_GLSL
#define LUMI_HDR_LAYOUT_GLSL

// Tile offset in taaHistTex (3x3 display tiles) for the final resolved HDR color.
ivec2 cameraHdrTileOffset(ivec2 res) {
    #ifdef RCAS_ACTIVE
        return fsr3RcasTileOff(res);
    #else
        return fsr3HistTileOff(frameCounter & 1, res);
    #endif
}

#endif
