// Compact eligible pairs before launching the ray tracing pass.
#include "/lib/RadianceCache.glsl"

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

    uint accum = meta & 1023u;

    // 3D spatial lattice refresh cadence (zero hash-stagger overlap):
    // - Freshly allocated patches (< SC_WARMUP_SAMPLES): warm up every 2 frames!
    // - Mature patches: lod 0 (0.5m) every 4 frames, lod 1 (1m) every 8 frames, lod 2/3 (2m/4m) every 16 frames!
    uint halfFrame = uint(frameCounter) >> 1u;
    uint lattice = uint(modCell.x + modCell.y * 2 + modCell.z * 3);
    if (accum >= SC_WARMUP_SAMPLES) {
        if (lod == 0u) {
            if (((lattice + halfFrame) & 1u) != 0u) return;
        } else if (lod == 1u) {
            if (((lattice + halfFrame) & 3u) != 0u) return;
        } else {
            if (((lattice + halfFrame) & 7u) != 0u) return;
        }
    }

    vec3 patchWorld = scCellCenter(modCell, lod);

    // Drop patches that drifted far outside our 160x96x160 voxel horizon.
    if (max(abs(patchWorld.x), abs(patchWorld.z)) > 110.0 || abs(patchWorld.y) > 72.0) {
        return;
    }

    // Capacity is SC_PAIR_COUNT. A pair can append at most once.
    uint ticket = atomicAdd(scCache.updateCount, 1u);
    scCache.updatePairs[ticket] = pair;
}
