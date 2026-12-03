#version 430 compatibility

#include "/lib/Clouds.glsl"
#include "/lib/ScreenCloudTiles.glsl"

layout(local_size_x = CLOUD_TILE_SIZE, local_size_y = CLOUD_TILE_SIZE) in;

#if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
layout(rgba16f) uniform writeonly image2D scratchImg;
#endif

void main() {
    #if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
    uint index = gl_WorkGroupID.x + gl_WorkGroupID.y * gl_NumWorkGroups.x;
    if (index >= cloudTiles.count) return;
    uint lane = gl_LocalInvocationIndex;
    uint mask = cloudTiles.data[3u * index + 1u + lane / 32u];
    if ((mask & (1u << (lane % 32u))) == 0u) return;

    uint tile = cloudTiles.data[3u * index];
    uint rowWidth = (uint(renderRes().x) + uint(2 * CLOUD_TILE_SIZE - 1)) / uint(2 * CLOUD_TILE_SIZE);
    ivec2 px = ivec2(tile % rowWidth, tile / rowWidth) * CLOUD_TILE_SIZE + ivec2(gl_LocalInvocationID.xy);
    // The composite interpolates on a uniform two-pixel grid, including the last partial tile.
    vec2 center = vec2(px * 2 + 1);
    vec3 ray = normalize(mat3(gbufferModelViewInverse) * screenToView(vec3(center * texelSize(), 1.0)));
    vec3 origin = nubisCamera();
    vec2 first, second;
    nubisViewSpans(origin, ray, nubisTraceDistance, first, second);
    vec4 cloud = nubisTraceSpans(origin, ray, first, second, nubisViewSteps, nubisJitter(px));
    imageStore(scratchImg, px, cloud);
    #endif
}
