#version 430 compatibility
#include "/lib/Clouds.glsl"
#include "/lib/ScreenCloudTiles.glsl"
layout(local_size_x = 8, local_size_y = 8) in;
#if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
#include "/lib/NubisGroup.glsl"
#endif
void main() {
    #if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
    uint page = cloudTiles.words[cloudJobSlot(gl_WorkGroupID.y)];
    uint site = gl_WorkGroupID.x;
    ivec2 local = ivec2(site % uint(cloudStoredSide), site / uint(cloudStoredSide));
    ivec2 p = cloudPageSide * ivec2(page % uint(cloudPageGrid.x), page / uint(cloudPageGrid.x)) + local - cloudBorder;
    p = ivec2((p.x + cloudChartSize.x) % cloudChartSize.x, clamp(p.y, 0, cloudChartSize.y-1));
    vec2 uv = (vec2(p) + vec2(0.5, 0.0)) / vec2(cloudChartSize.x, cloudChartSize.y - 1);
    vec3 ray = cloudDomeUVToDir(uv);
    float distance;
    vec4 cloud = nubisGroupTrace(ray, nubisViewSteps, stbn2D(p, 0, 3u).x, distance);
    if (gl_LocalInvocationIndex == 0u) {
        uint i = cloudFieldWord(page, local);
        cloudTiles.words[i] = packHalf2x16(cloud.rg);
        cloudTiles.words[i + 1u] = packHalf2x16(cloud.ba);
        cloudTiles.words[i + 2u] = floatBitsToUint(distance);
    }
    #endif
}
