#ifndef LUMI_CURRENT_DEPTH_GLSL
#define LUMI_CURRENT_DEPTH_GLSL

#include "/lib/history/GuideLayout.glsl"

uniform sampler2D prevGuideTex;

// D13 publishes positive view-space depth for the chosen terrain, including
// LOD geometry. Zero is sky and negative depth belongs to the hand.
float currentOpaqueDepth(ivec2 px) {
    return texelFetch(prevGuideTex, px + prevGuideOffset(frameCounter), 0).w;
}

#endif
