#include "/program/IrisBindings.glsl"
#include "/lib/surface/GBuffer.glsl"
#include "/lib/compat/DistantSurface.glsl"

in vec4 lodColor;
in vec2 lodLight;
flat in vec3 lodNormal;
flat in int lodMaterial;
/* RENDERTARGETS: 1,2 */
layout(location = 0) out uvec2 materialOut;
layout(location = 1) out uvec2 surfaceOut;

void main() {
    if (any(greaterThanEqual(ivec2(gl_FragCoord.xy), renderRes()))) discard;
    bool leaves = lodMaterial == DH_BLOCK_LEAVES;
    float emission = float(lodMaterial == DH_BLOCK_LAVA || lodMaterial == DH_BLOCK_ILLUMINATED);
    vec3 albedo = distantSurfaceColor(lodColor.rgb);
    materialOut = packGBuffer0(albedo, 1.0, 0.04, emission, 0.0, leaves, 1.0, false, false);
    surfaceOut = packGBuffer1(lodNormal, lodNormal, lodLight, 1.0, false);
}
