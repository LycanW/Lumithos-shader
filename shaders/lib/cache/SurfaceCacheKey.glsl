#ifndef LIB_SURFACE_CACHE_KEY_GLSL
#define LIB_SURFACE_CACHE_KEY_GLSL


const vec3 scLodBoundary = vec3(14.0, 36.0, 80.0);
const vec3 scLodBoundarySq = scLodBoundary * scLodBoundary;

uint scSelectLod(vec3 worldPos) {
    float d2 = dot(worldPos, worldPos);
    if (d2 < scLodBoundarySq.x) return 0u;
    if (d2 < scLodBoundarySq.y) return 1u;
    if (d2 < scLodBoundarySq.z) return 2u;
    return 3u;
}

float scCellSize(uint lod) {
    return 0.5 * float(1u << lod);
}

// Measure both sides of a boundary in the coarser level's cells. The
// outer cell warms the next history before the inner cell needs it.
const float SC_LOD_BLEND_CELLS = 1.0;
const float SC_LOD_SHARE_CELLS = SC_LOD_BLEND_CELLS + 1.0;

uint scNeighborLod(vec3 p, uint lod, out float gap) {
    float d = length(p);
    float size = scCellSize(lod);
    float inward = lod > 0u ? (d - scLodBoundary[lod - 1u]) / size : SC_LOD_SHARE_CELLS;
    float outward = lod < 3u ? (scLodBoundary[lod] - d) / (2.0 * size) : SC_LOD_SHARE_CELLS;
    gap = min(inward, outward);
    if (gap >= SC_LOD_SHARE_CELLS) return lod;
    return inward < outward ? lod - 1u : lod + 1u;
}

vec3 scShiftedPosition(vec3 worldPos, vec3 normal, float cellSize) {
    return worldPos + cameraPositionFract + normal * (0.04 * cellSize);
}

ivec3 scCellFromShifted(vec3 shifted, uint lod) {
    if (lod == 0u) {
        return ((cameraPositionInt & 255) << 1) + ivec3(floor(shifted * 2.0));
    }
    int shift = int(lod - 1u);
    return worldBlockFromShifted(shifted) >> shift;
}

ivec3 scWorldCell(vec3 worldPos, vec3 normal, uint lod) {
    return scCellFromShifted(scShiftedPosition(worldPos, normal, scCellSize(lod)), lod);
}

// Cell coordinates wrap every 512 cells per axis.
// bits [0..8] = cell.x, [9..17] = cell.y, [18..26] = cell.z, [27..29] = faceIdx+1 (1..6, never 0!), [30..31] = lod
uint scPackKey(ivec3 cell, uint faceIdx, uint lod) {
    uint kx = uint(cell.x) & 511u;
    uint ky = uint(cell.y) & 511u;
    uint kz = uint(cell.z) & 511u;
    return kx | (ky << 9u) | (kz << 18u) | ((faceIdx + 1u) << 27u) | ((lod & 3u) << 30u);
}

uint scKeyLod(uint key) { return key >> 30u; }

uint scSurfaceKey(vec3 p, vec3 ng, uint face, uint lod) {
    return scPackKey(scWorldCell(p, ng, lod), face, lod);
}

uint scSurfaceKey(vec3 p, vec3 ng, uint lod) {
    return scSurfaceKey(p, ng, voxelFaceIndex(ng, true), lod);
}

// Recover the centre voxel relative to this frame's grid. The packed
// coordinates wrap in units of the chosen cache level, not in blocks.
ivec3 scCenterVoxel(uint key) {
    int lod = int(scKeyLod(key));
    ivec3 cell = ivec3(uvec3(key, key >> 9u, key >> 18u) & 511u);
    ivec3 cam = cameraPositionInt * 2;
    ivec3 delta = ((cell - (cam >> lod) + 256) & 511) - 256;
    int size = 1 << lod;
    return ivec3(VOXEL_GRID_CENTER) + ((delta * size + size / 2 - (cam & (size - 1))) >> 1);
}

#endif
