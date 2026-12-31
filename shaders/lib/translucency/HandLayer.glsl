#ifndef LUMI_HAND_LAYER_GLSL
#define LUMI_HAND_LAYER_GLSL

#include "/lib/core/Bilinear.glsl"
#include "/lib/translucency/TranslucentLayer.glsl"

uniform sampler2D colortex9;
uniform sampler2D colortex13;

vec4 sampleRenderBilinear(sampler2D tex, vec2 renderPos, ivec2 rRes) {
    return sampleBilinearRect(tex, renderPos - 0.5, ivec2(0), rRes);
}

void readHandLayer(ivec2 px, out vec3 hand, out vec3 handTransmission) {
    hand = vec3(0.0);
    handTransmission = vec3(1.0);
    if (renderScaleFactor < 1.0) {
        ivec2 rRes = renderRes();
        vec2 rPos = (vec2(px) + 0.5) * renderScaleRatio();
        vec4 r = sampleRenderBilinear(colortex9, rPos, rRes);
        if (r.b > 0.0) readLayerRGB(r.rg, sampleRenderBilinear(colortex13, rPos, rRes).rg,
                                  sampleRenderBilinear(colortex15, rPos, rRes).rg, hand, handTransmission);
    } else {
        vec4 r = texelFetch(colortex9, px, 0);
        if (r.b > 0.0) readLayerRGB(r.rg, texelFetch(colortex13, px, 0).rg,
                                  texelFetch(colortex15, px, 0).rg, hand, handTransmission);
    }
}

#endif
