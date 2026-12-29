#define STAGE_CLOUD_SKY_WRITE
#include "/fx/lib/Clouds.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
#if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1
#include "/fx/lib/NubisGroup.glsl"
const ivec3 workGroups = ivec3(128, 64, 1);
#else
const ivec3 workGroups = ivec3(16, 8, 1);
#endif

void main() {
    #ifdef VOLUMETRIC_CLOUDS
    #if CLOUD_MODE == 1
    ivec2 px = ivec2(gl_WorkGroupID.xy);
    if (nubisDomeRefresh == 0) {
        if (any(greaterThanEqual(px, CLOUD_SKY_RES / nubisDomeInterleave))) return;
        int phase = frameCounter % (nubisDomeInterleave.x * nubisDomeInterleave.y);
        px = px * nubisDomeInterleave + ivec2(phase % nubisDomeInterleave.x, phase / nubisDomeInterleave.x);
    }
    #else
    ivec2 px = ivec2(gl_GlobalInvocationID.xy);
    #endif
    vec2 uv = vec2(px) / vec2(CLOUD_SKY_RES - 1);
    vec3 ray = cloudDomeUVToDir(uv);
    const int steps = 28;
    #if CLOUD_MODE == 1
    float distance;
    vec4 cloud = nubisGroupTrace(ray, steps, 0.5, distance);
    if (gl_LocalInvocationIndex == 0u) imageStore(colorimg10, px, cloud);
    #else
    imageStore(colorimg10, px, traceClouds(ray, 1e6, steps));
    #endif
    #endif
}
