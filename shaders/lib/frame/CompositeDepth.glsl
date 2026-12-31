#ifndef LIB_COMPOSITE_DEPTH_GLSL
#define LIB_COMPOSITE_DEPTH_GLSL

#include "/lib/frame/Projection.glsl"

#include "/lib/translucency/TranslucentLayer.glsl"

#include "/lib/upscale/FSR3.glsl"

// Front depth before first-person overlays, including any native/LOD water overlap.
uniform sampler2D colortex7;
uniform sampler2D colortex8;
uniform sampler2D colortex9;

float worldFrontDepth(ivec2 px) {
    float depth = texelFetch(depthtex0, px, 0).r;
    bool handOverlay = texelFetch(colortex9, px, 0).b > 0.0;
    #ifdef LOD_MOD_ACTIVE
        bool nativeWater = texelFetch(colortex8, px, 0).a < 0.5;
    #else
        const bool nativeWater = false;
    #endif
    if (handOverlay || nativeWater) {
        vec2 worldDepth = texelFetch(colortex8, px, 0).rg;
        if (handOverlay) depth = texelFetch(depthtex1, px, 0).r;
        if (worldDepth != vec2(0.0)) depth = min(depth, unpackLayerDepth(worldDepth));
    }
    #ifdef LOD_MOD_ACTIVE
        if (nativeWater && depth < 0.999999) return extendedDepth(linearizeDepth(depth));
    #endif
    return fsr3SceneDepth(px, depth, false);
}

#endif
