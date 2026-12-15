#ifndef LIB_SURFACE_CACHE_PUBLISH_GLSL
#define LIB_SURFACE_CACHE_PUBLISH_GLSL

#include "/lib/SurfaceCacheStorage.glsl"

uint scInvocationIndex() {
    uvec3 groups = gl_NumWorkGroups, id = gl_WorkGroupID;
    uint group = id.x + groups.x * (id.y + groups.y * id.z);
    return group * (gl_WorkGroupSize.x * gl_WorkGroupSize.y * gl_WorkGroupSize.z) + gl_LocalInvocationIndex;
}

void scResolveRequest(uint slot) {
    uint requested = scCache.requests[slot];
    uint key = scReadKey(slot);
    if (requested == 0u && key == 0u) return;
    uint frame = scCurrFrame14();
    if (requested != 0u) {
        if (key == 0u) {
            // Setup and retirement already cleared the radiance of every free slot.
            scCache.entries[slot].x = requested;
            scWriteMeta(slot, scPackMeta(0u, frame, 0x77u));
        } else {
            uint meta = scReadMeta(slot);
            scWriteMeta(slot, scPackMeta(meta & 1023u, frame, meta >> 24u));
        }
        scCache.requests[slot] = 0u;
    } else {
        if (scFrameAge(scReadMeta(slot)) >= SC_STALE_FRAMES) {
            scClearEntry(slot);
        }
    }
}

#endif
