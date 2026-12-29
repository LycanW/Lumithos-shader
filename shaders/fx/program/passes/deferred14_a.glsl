#define SCREEN_CLOUD_TILES_WRITE
#include "/fx/lib/Clouds.glsl"
#include "/fx/lib/ScreenCloudTiles.glsl"
layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(48, 1, 1); // One lane per angular page.
void main() {
    #if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
    uint page = gl_GlobalInvocationID.x;
    if (page >= cloudPageCount) return;
    uint request = cloudTiles.words[page];
    cloudTiles.words[page] = 0u;

    uint now = cloudFrameStamp(), cut = cloudCutStamp();
    uint residentSlot = cloudResidentSlot(page);
    // Also clear stamps on the cut itself, in case the frame counter restarted.
    if (cut == now) cloudTiles.words[residentSlot] = 0u;
    if (request == 0u || cut > now || cloudTiles.command.w != now) return;
    uint stamp = cloudTiles.words[residentSlot];
    // One append per page, to exactly one queue: each has room for all 3072
    // pages. Both queues contribute rows to a single transport dispatch.
    if (!cloudStampValid(stamp, cut, now) || now - stamp > uint(cloudUpdatePeriod)) {
        uint row = atomicAdd(cloudTiles.fullCount, 1u);
        atomicAdd(cloudTiles.command.y, cloudRowsPerPage);
        cloudTiles.words[cloudFullSlot(row)] = page;
    } else {
        uint row = atomicAdd(cloudTiles.partialCount, 1u);
        if (row % cloudJobsPerRow == 0u) atomicAdd(cloudTiles.command.y, 1u);
        // Snapshot the phase in the job; the four tracing groups may finish in
        // any order and must not read the cursor while one of them advances it.
        uint phase = cloudTiles.words[cloudCursorSlot(page)];
        cloudTiles.words[cloudPartialSlot(row)] = page + cloudPageCount * phase;
    }
    #endif
}
