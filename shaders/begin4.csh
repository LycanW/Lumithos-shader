#version 430 compatibility

// Pass: Upper-Hemisphere Volumetric Blocky Cloud Reflection Dome (128 x 64)
// Feeds mirror reflections, rough speculars, water reflections, diffuse GI sky rays, and hand sky irradiance.
#define STAGE_CLOUD_SKY_WRITE
#include "/lib/Clouds.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
const ivec3 workGroups = ivec3(16, 8, 1); // exact 128 x 64

void main() {
    #ifdef VOLUMETRIC_CLOUDS
    ivec2 px = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(px, CLOUD_SKY_RES))) return;

    vec2 uv = vec2(px) / vec2(CLOUD_SKY_RES - 1);
    vec3 rayDir = cloudDomeUVToDir(uv);

    vec4 cloud = traceBlockyClouds(rayDir, 1e6, 28);
    imageStore(colorimg10, px, cloud);
    #endif
}
