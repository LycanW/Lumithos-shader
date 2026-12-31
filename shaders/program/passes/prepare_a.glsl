// Mark full sprite UVs after shadow capture. The terrain traversal.w scratch
// word is consumed before prepare2_d publishes pair boxes in traversal.zw.
#define STAGE_CUTOUT_KEYS
#include "/program/IrisBindings.glsl"
#ifdef TRACK2_CUTOUT_BOUNDS
#include "/lib/scene/VoxelOccupancy.glsl"
#include "/lib/scene/CutoutBounds.glsl"
#endif
layout(local_size_x = 128) in;
const ivec3 workGroups = ivec3(1024, 1, 1);

void main() {
#ifdef TRACK2_CUTOUT_BOUNDS
    uint limit = min(primPool.primCount, terrainPrimitiveCapacity());
    uint id = gl_GlobalInvocationID.x;
    if (id >= limit) return;
    ivec2 size = textureSize(lumiBlockAtlas, 0);
    bool supported = all(greaterThanEqual(size, ivec2(32))) && all(lessThanEqual(size, ivec2(16384)))
                  && all(equal(size & 1, ivec2(0))) && textureQueryLevels(lumiBlockAtlas) >= 2;
    if (!supported) return;
    for (; id < limit; id += gl_NumWorkGroups.x * gl_WorkGroupSize.x) {
        uint descriptor = cutoutKey(PRIM_MATERIAL(id), vec2(size));
        if (descriptor == 0u) continue;
        // Capture clears w. Tag only eligible records: 127 is outside the
        // [0,126] range of the low X field of any published pair bounds.
        PRIM_TRAVERSAL(id).w = (descriptor << 7u) | 127u;
        atomicMax(spriteBounds[spriteSlot(descriptor)].x, descriptor);
    }
#endif
}
