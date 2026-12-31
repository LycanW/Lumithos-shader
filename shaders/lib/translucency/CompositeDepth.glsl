#ifndef LIB_COMPOSITE_DEPTH_GLSL
#define LIB_COMPOSITE_DEPTH_GLSL

#include "/lib/frame/Projection.glsl"

#include "/lib/translucency/TranslucentLayer.glsl"

#include "/lib/compat/DistantDepth.glsl"

float compositeSceneDepth(ivec2 px, float nativeDepth, bool opaqueOnly) {
    #ifdef LOD_MOD_ACTIVE
        bool native = nativeDepth < 0.999999;
        float z = native ? linearizeDepth(nativeDepth) : 0.0;
        if (opaqueOnly && native) return extendedDepth(z);
        vec3 lodView;
        bool hasLod = opaqueOnly ? distantViewAt(LOD_DEPTH_OPAQUE, px, lodView) : distantViewAt(LOD_DEPTH_LIVE, px, lodView);
        if (hasLod && (!native || -lodView.z < z)) {
            // Native opaque fragments own overlap pixels. Only a visible LOD
            // translucent in front of them can supply a nearer motion depth.
            vec3 lodOpaque;
            if (!native || !distantViewAt(LOD_DEPTH_OPAQUE, px, lodOpaque) || lodView.z > lodOpaque.z)
                z = -lodView.z;
        }
        return z > 0.0 ? extendedDepth(z) : 1.0;
    #else
        return nativeDepth;
    #endif
}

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
    return compositeSceneDepth(px, depth, false);
}

#endif
