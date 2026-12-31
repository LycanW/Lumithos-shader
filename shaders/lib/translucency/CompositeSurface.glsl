#ifndef LUMI_COMPOSITE_SURFACE_GLSL
#define LUMI_COMPOSITE_SURFACE_GLSL

#include "/lib/surface/GBuffer.glsl"
#include "/lib/translucency/CompositeDepth.glsl"

// Native GBuffer attributes and resolved depths describe the same pixel.
// Keep native depth for material tests even when the front is distant water.
struct CompositeSurface {
    float nativeDepth;
    float frontDepth;
    float opaqueDepth;
    bool hand;
    bool entity;
    float roughness;
    float f0;
    vec3 geoNormal;
    vec3 shadeNormal;
};

CompositeSurface readCompositeSurface(ivec2 px) {
    CompositeSurface surface;
    surface.nativeDepth = texelFetch(depthtex1, px, 0).r;
    surface.frontDepth = worldFrontDepth(px);
    surface.opaqueDepth = compositeSceneDepth(px, surface.nativeDepth, true);

    surface.hand = false;
    surface.entity = false;
    surface.roughness = 1.0;
    surface.f0 = 0.0;
    surface.geoNormal = vec3(0.0, 1.0, 0.0);
    surface.shadeNormal = vec3(0.0, 1.0, 0.0);

    if (surface.nativeDepth < 0.999999) {
        readGBufferSpecMask(px, surface.roughness, surface.f0, surface.hand);
        readGBufferFlags(px, surface.hand, surface.entity);
        readGBufferNormals(px, surface.geoNormal, surface.shadeNormal);
    }
    return surface;
}

struct ResolvedScene {
    vec3 hdr;
    float transmissionMask;
    bool translucent;
    bool onlyLodWater;
};

#endif
