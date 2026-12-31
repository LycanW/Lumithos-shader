#include "/program/IrisBindings.glsl"
#include "/lib/core/Color.glsl"
#include "/lib/translucency/TranslucentLayer.glsl"


in vec4 vColor;

/* RENDERTARGETS: 6,7,14 */
layout(location = 0) out vec4 layerR;
layout(location = 1) out vec4 layerG;
layout(location = 2) out vec4 layerB;

void main() {
    if (renderScaleFactor < 1.0 && any(greaterThanEqual(ivec2(gl_FragCoord.xy), renderRes()))) discard;
    writeLayerRGB(srgbToLinear(vColor.rgb) * vColor.a, vec3(1.0 - vColor.a), layerR, layerG, layerB);
}
