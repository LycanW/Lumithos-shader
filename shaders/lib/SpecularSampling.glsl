#ifndef LIB_SPECULAR_SAMPLING_GLSL
#define LIB_SPECULAR_SAMPLING_GLSL

#include "/lib/Resources.glsl"

int glossRowParity(int x) {
    return (x ^ frameCounter) & 1;
}

bool glossTraced(ivec2 p) {
    #ifdef SPECULAR_CHECKERBOARD
        return (p.y & 1) == glossRowParity(p.x);
    #else
        return true;
    #endif
}

// Both fields use the full-screen dispatch. Each column covers adjacent row pairs.
// The second field only traces mirrors. The 8-row dispatch padding covers odd heights.
ivec2 specularPixel(ivec2 tid, int height, out ivec2 noisePixel, out bool mirrorOnly) {
    #ifdef SPECULAR_CHECKERBOARD
        int rows = (height + 1) >> 1;
        mirrorOnly = tid.y >= rows;
        int field = int(mirrorOnly);
        int y = (tid.y - field * rows) * 2 + (glossRowParity(tid.x) ^ field);
        ivec2 px = ivec2(tid.x, y);
        noisePixel = mirrorOnly ? px : ivec2(px.x >> 1, px.y);
        return px;
    #else
        mirrorOnly = false;
        noisePixel = tid;
        return tid;
    #endif
}

#endif
