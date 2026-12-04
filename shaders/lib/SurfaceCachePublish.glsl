#ifndef LIB_SURFACE_CACHE_PUBLISH_GLSL
#define LIB_SURFACE_CACHE_PUBLISH_GLSL

#define STAGE_CACHE_PUBLISH
#include "/lib/Resources.glsl"

uint scInvocationIndex() {
    uvec3 groups = gl_NumWorkGroups, id = gl_WorkGroupID;
    uint group = id.x + groups.x * (id.y + groups.y * id.z);
    return group * (gl_WorkGroupSize.x * gl_WorkGroupSize.y * gl_WorkGroupSize.z) + gl_LocalInvocationIndex;
}

void scPublishLighting(uint pair) {
    uint even = 2u * pair;
    uint meta = scWork.words[even];
    if (meta == 0u) return; // A completed sample always has a positive accumulation count.
    uint slot = even + (uint(frameCounter) & 1u);
    scTable.entries[slot].meta = meta;
    scTable.entries[slot].rad = uvec2(scWork.words[even + 1u], scWork.words[SC_TOTAL_SLOTS + pair]);
    scWork.words[even] = 0u;
    scWork.words[even + 1u] = 0u;
}

void scResolveRequest(uint slot) {
    uint requested = scWork.words[slot];
    uint key = scTable.entries[slot].key;
    if (requested == 0u && key == 0u) return;
    uint frame = scCurrFrame14();
    if (requested != 0u) {
        if (key == 0u) {
            // Setup and retirement already cleared the radiance of every free slot.
            scTable.entries[slot].key = requested;
            scTable.entries[slot].meta = scPackMeta(0u, frame, 0x77u);
        } else {
            uint meta = scTable.entries[slot].meta;
            scTable.entries[slot].meta = scPackMeta(meta & 1023u, frame, meta >> 24u);
        }
        scWork.words[slot] = 0u;
    } else {
        uint lastFrame = (scTable.entries[slot].meta >> 10u) & 16383u;
        if (((frame - lastFrame) & 16383u) >= SC_STALE_FRAMES) {
            scTable.entries[slot] = SurfaceCacheEntry(0u, 0u, uvec2(0u));
        }
    }
}

#endif
