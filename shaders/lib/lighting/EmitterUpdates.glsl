#ifndef LIB_EMITTER_UPDATES_GLSL
#define LIB_EMITTER_UPDATES_GLSL
#include "/lib/lighting/EmitterStorage.glsl"

// The first rows of cellMeta.w describe occupancy. The remaining words
// hold a receiver mask for this frame's local-light additions and removals.
// Divide each light cell into 2x2x2 receiver cells. Each X row
// fits in a single word, with no extra storage or image bindings.
const int EDIT_CELL = LIGHT_CELL_SIZE / 2;
const int EDIT_XZ = VOXEL_RES_XZ / EDIT_CELL;
const int EDIT_Y = VOXEL_RES_Y / EDIT_CELL;
const int EDIT_ROWS = EDIT_Y * EDIT_XZ;
const int EDIT_BASE = LIGHT_CELL_Y * LIGHT_CELL_XZ;
const int EDIT_FLAGS = EDIT_BASE + EDIT_ROWS;

bool localEmittersChanged(ivec3 voxel) {
    if (lightList.cellMeta[EDIT_FLAGS].w == 0u || !inVoxelBounds(voxel)) return false;
    ivec3 cell = voxel / EDIT_CELL;
    uint row = lightList.cellMeta[EDIT_BASE + cell.y * EDIT_XZ + cell.z].w;
    return (row & (1u << uint(cell.x))) != 0u;
}
#endif
