#ifndef LUMI_LIGHT_HISTORY_VALIDITY_GLSL
#define LUMI_LIGHT_HISTORY_VALIDITY_GLSL

#include "/lib/frame/AtlasLayout.glsl"

// A completed resolve publishes the only frame and dimensions allowed to reuse it.
vec3 lightHistoryStamp(int frame) {
    return vec3(float(frame), screenSize());
}

bool lightHistoryValid(sampler2D atlas, int frame) {
    return frame > 0 && all(equal(texelFetch(atlas, LIGHT_HISTORY_TEXEL, 0).xyz, lightHistoryStamp(frame)));
}

#endif
