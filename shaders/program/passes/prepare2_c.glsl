// Compact accepted emitter IDs into per-cell ranges for the camera
// and publish the emitter snapshot used to refresh the alias grid.
#include "/program/IrisBindings.glsl"
#include "/lib/lighting/EmitterIndex.glsl"
#include "/lib/lighting/EmitterUpdates.glsl"
#include "/lib/lighting/EmitterOrder.glsl"

layout(local_size_x = 512) in;
const ivec3 workGroups = ivec3(1, 1, 1);

shared uint bases[LIGHT_CELL_TOTAL];
shared uint counts[LIGHT_CELL_TOTAL];
#include "/lib/lighting/EmitterScan.glsl"
shared uint setChanged;
const uint WEIGHTS_CHANGED = 1u;
const uint MEMBERSHIP_CHANGED = 2u;

// Invalidate receivers near an edited source. The same radius used for
// local lights controls history invalidation only, never ray visibility.
// Rasterize one span per intersected row of 8-block cells. Bitwise OR
// merges overlapping regions without an additional pass or allocation.
shared uint changedRows[EDIT_ROWS];
const uint MEMBER_WORDS = (MAX_SCENE_LIGHTS + 31u) / 32u;
shared uint previousMembers[MEMBER_WORDS];

void markEmitterEdit(ivec3 voxel, uint fluxAndReach) {
    if (!inVoxelBounds(voxel)) return;
    // A source crossing the capacity cutoff changes the sampling table, but
    // only the intersection of the two evaluated prefixes can prove an edit.
    uint limit = min(lightList.claimLimit, lightList.previousClaimLimit);
    if (limit != CLAIM_MASK && claimKey(voxelLinearIndex(voxel)) > limit) return;
    vec3 centre = (vec3(voxel) + 0.5) / float(EDIT_CELL);
    float radius = unpackHalf2x16(fluxAndReach).y / float(EDIT_CELL);
    ivec2 low = max(ivec2(floor(centre.yz - radius)), ivec2(0));
    ivec2 high = min(ivec2(floor(centre.yz + radius)), ivec2(EDIT_Y - 1, EDIT_XZ - 1));
    for (int y = low.x; y <= high.x; ++y) {
        for (int z = low.y; z <= high.y; ++z) {
            vec2 d = max(abs(vec2(y, z) + 0.5 - centre.yz) - 0.5, vec2(0.0));
            float span2 = radius * radius - dot(d, d);
            if (span2 < 0.0) continue;
            float dx = sqrt(span2);
            int x0 = max(0, int(floor(centre.x - dx)));
            int x1 = min(EDIT_XZ - 1, int(floor(centre.x + dx)));
            uint bits = ((2u << x1) - 1u) & (0xffffffffu << x0);
            atomicOr(changedRows[y * EDIT_XZ + z], bits);
        }
    }
}

void main() {
    uint lane = gl_LocalInvocationIndex;
    uint count = emitterCandidateCount();
    if (lane < uint(EDIT_ROWS)) changedRows[lane] = 0u;
    if (lane < MEMBER_WORDS) previousMembers[lane] = 0u;

    // 1) Parallel exclusive scan over the 600 cell counts (2 elements per lane across 512 lanes).
    uint c0 = (lane < LIGHT_CELL_TOTAL) ? lightList.cellMeta[lane].y : 0u;
    uint id1 = lane + 512u;
    uint c1 = (id1 < LIGHT_CELL_TOTAL) ? lightList.cellMeta[id1].y : 0u;
    uint base0 = emitterExclusiveScan(c0 + c1);
    if (lane < LIGHT_CELL_TOTAL) {
        bases[lane] = base0;
        counts[lane] = c0;
        lightList.cellMeta[lane].x = base0;
    }
    if (id1 < LIGHT_CELL_TOTAL) {
        uint base1 = base0 + c0;
        bases[id1] = base1;
        counts[id1] = c1;
        lightList.cellMeta[id1].x = base1;
    }
    barrier();

    // Each accepted voxel owns exactly one emitter. Compare the previous set
    // through that index before overwriting it, independent of scatter order.
    uint accepted = emitterScanTotal();
    uint previous = EMITTER_SET_SIZE;
    if (lane == 0u) setChanged = accepted != previous ? MEMBERSHIP_CHANGED : 0u;
    barrier();
    // Index the old snapshot by current candidate. Equal counts alone
    // cannot distinguish exchanging two lights from an unchanged set.
    for (uint i = lane; i < previous; i += gl_WorkGroupSize.x) {
        uvec4 old = uvec4(EMITTER_HISTORY(i), EMITTER_HISTORY_SHAPE(i));
        ivec3 voxel = decodeWorldVoxelKey(old.x);
        uint raw = EMITTER_INVALID_INDEX;
        if (!inVoxelBounds(voxel) || !findEmitter(voxel, raw) || raw >= count) {
            atomicOr(setChanged, MEMBERSHIP_CHANGED);
            markEmitterEdit(voxel, old.y);
            continue;
        }
        atomicOr(previousMembers[raw >> 5u], 1u << (raw & 31u));
        if (any(notEqual(old, emitterGridRecord(raw)))) atomicOr(setChanged, WEIGHTS_CHANGED);
    }
    memoryBarrierBuffer();
    barrier();
    if (lane == 0u) {
        if (setChanged != 0u) lightList.emitterRevision++;
        if ((setChanged & MEMBERSHIP_CHANGED) != 0u)
            EMITTER_MEMBERSHIP_REVISION = lightList.emitterRevision;
        EMITTER_SET_SIZE = accepted;
        lightList.cellMeta[EDIT_FLAGS].w = setChanged & MEMBERSHIP_CHANGED;
    }

    // Scatter IDs and update membership without rebuilding a second sampling distribution.
    for (uint i = lane; i < count; i += 512u) {
        uint ticket = lightList.pending[i];
        if (ticket == 0u) continue;
        uvec2 cellRank = decodeEmitterTicket(ticket);
        uint dst = bases[cellRank.x] + cellRank.y;
        uvec4 record = emitterGridRecord(i);
        if ((previousMembers[i >> 5u] & (1u << (i & 31u))) == 0u)
            markEmitterEdit(ivec3(floor(lightList.lights[i].posAndPower.xyz)), record.y);
        EMITTER_HISTORY(dst) = record.xy;
        EMITTER_HISTORY_SHAPE(dst) = record.zw;
        lightList.compactRawIdx[dst] = i;
    }
    barrier();

    // The first 60 spare words index the 10-wide rows. All samplers use
    // the same mask, even when the camera moved since the previous frame.
    if (lane < uint(LIGHT_CELL_Y * LIGHT_CELL_XZ)) {
        uint mask = 0u;
        for (uint x = 0u; x < uint(LIGHT_CELL_XZ); ++x)
            mask |= uint(counts[lane * uint(LIGHT_CELL_XZ) + x] != 0u) << x;
        lightList.cellMeta[lane].w = mask;
    }

    if (lane < uint(EDIT_ROWS) && (setChanged & MEMBERSHIP_CHANGED) != 0u)
        lightList.cellMeta[EDIT_BASE + lane].w = changedRows[lane];
}
