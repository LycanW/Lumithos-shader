#version 430 compatibility
#include "/lib/Clouds.glsl"
#include "/lib/ScreenCloudTiles.glsl"
layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(48, 1, 1); // One lane per angular page.
void main() {
    #if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
    uint page = gl_GlobalInvocationID.x;
    if (page >= uint(cloudPageCount)) return;
    uint stamp = uint(frameCounter) + 1u;
    uint request = cloudTiles.words[page];
    cloudTiles.words[page] = 0u;
    bool reset = frameCounter == nubisFrames[frameCounter % cloudFrames].viewport.w;
    if (reset) cloudTiles.words[cloudCaptureSlot(page)] = 0u;
    if (request == 0u) return;
    uvec2 tile = uvec2(page % uint(cloudPageGrid.x), page / uint(cloudPageGrid.x));
    // Distribute refreshes across both azimuth and elevation each frame.
    uint sub = (tile.x + 3u * tile.y) & 7u;
    uint phase = (sub + 8u * ((tile.y + 3u * sub) & 7u) + (tile.x / 8u) * 13u + (tile.y / 8u) * 29u) % uint(cloudUpdatePeriod);
    if (!reset && request == 1u && uint(frameCounter) % uint(cloudUpdatePeriod) != phase) return;
    cloudTiles.words[cloudCaptureSlot(page)] = stamp;
    uint job = atomicAdd(cloudTiles.command.y, 1u);
    cloudTiles.words[cloudJobSlot(job)] = page;
    #endif
}
