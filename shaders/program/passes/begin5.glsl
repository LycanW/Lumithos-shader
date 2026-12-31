
#define STAGE_CLOUD_LIGHT_WRITE
#include "/program/IrisBindings.glsl"
#include "/lib/environment/Clouds.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
const ivec3 workGroups = ivec3(24, 24, 1);

void main() {
    #if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && defined(CLOUD_SHADOWS)
    ivec2 px = ivec2(gl_GlobalInvocationID.xy);
    vec2 uv = (vec2(px) + 0.5) / vec2(imageSize(colorimg12));
    vec2 xz = (uv - 0.5) * nubisShadowExtent;
    float shadow = nubisShadowTransmittance(vec3(xz.x, 0.0, xz.y), getShadowLightDir());
    imageStore(colorimg12, px, vec4(shadow, 0.0, 0.0, 1.0));
    #endif
}
