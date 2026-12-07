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
    uint meta = SC_WORK_WORD(even);
    if (meta == 0u) return; // A completed sample always has a positive accumulation count.
    uint slot = even + (uint(frameCounter) & 1u);
    scWriteMeta(slot, meta);
    scWriteRad(slot, uvec2(SC_WORK_WORD(even + 1u), SC_WORK_WORD(SC_TOTAL_SLOTS + pair)));
    SC_WORK_WORD(even) = 0u;
    SC_WORK_WORD(even + 1u) = 0u;
}

void scResolveRequest(uint slot) {
    uint requested = SC_WORK_WORD(slot);
    uint key = scReadKey(slot);
    if (requested == 0u && key == 0u) return;
    uint frame = scCurrFrame14();
    if (requested != 0u) {
        if (key == 0u) {
            // Setup and retirement already cleared the radiance of every free slot.
            scWriteKey(slot, requested);
            scWriteMeta(slot, scPackMeta(0u, frame, 0x77u));
        } else {
            uint meta = scReadMeta(slot);
            scWriteMeta(slot, scPackMeta(meta & 1023u, frame, meta >> 24u));
        }
        SC_WORK_WORD(slot) = 0u;
    } else {
        uint lastFrame = (scReadMeta(slot) >> 10u) & 16383u;
        if (((frame - lastFrame) & 16383u) >= SC_STALE_FRAMES) {
            scClearEntry(slot);
        }
    }
}

#endif
