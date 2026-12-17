// Only last frame's resolved keys, metadata and this frame's camera are needed.
// Begin resets the counter. Select pairs immediately before prepare3 traces them.
#include "/lib/SurfaceCacheStorage.glsl"
#include "/lib/SurfaceCacheKey.glsl"

layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(2048, 1, 1);

void main() {
    uint pair = gl_GlobalInvocationID.x;
    if (pair >= SC_PAIR_COUNT) return;
    uint slot = scUpdateSlot(pair);

    uint key = scReadKey(slot);
    if (key == 0u) return;

    uint meta  = scReadMeta(slot);
    if (scFrameAge(meta) > SC_ACTIVE_WINDOW) return;

    ivec3 modCell;
    uint faceIdx, lod;
    scUnpackKey(key, modCell, faceIdx, lod);
    if (faceIdx >= 6u) return;

    // scUpdateSlot already accounts for the low bit of the period.
    uint periodShift = scUpdatePeriodShift(meta & 1023u, lod);
    uint mask = (1u << (periodShift - 1u)) - 1u;
    uint lattice = uint(modCell.x + modCell.y * 2 + modCell.z * 3);
    if (((lattice + (uint(frameCounter) >> 1u)) & mask) != 0u) return;

    vec3 patchWorld = scCellCenter(modCell, lod);

    // Drop patches that drifted far outside our 160x96x160 voxel horizon.
    if (max(abs(patchWorld.x), abs(patchWorld.z)) > 110.0 || abs(patchWorld.y) > 72.0) {
        return;
    }

    // Capacity is SC_PAIR_COUNT. A pair can append at most once.
    uint ticket = atomicAdd(scCache.updateCount, 1u);
    scCache.updatePairs[ticket] = pair;
}
