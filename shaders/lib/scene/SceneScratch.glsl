// Binding 9 is one arena with three non-overlapping lifetimes. Each owner
// requests its view once from its guarded header. Reject concurrent views.
#ifdef LUMI_SCENE_SCRATCH_BOUND
#error Conflicting uses of scene scratch (binding 9)
#endif
#define LUMI_SCENE_SCRATCH_BOUND

#if defined(LUMI_SCRATCH_SOURCE_ROWS)

// shadowcomp selects source IDs, shadowcomp1 publishes spatial aliases.
#ifdef SELECT_SCENE_SOURCES
layout(std430, binding = 9) coherent volatile restrict buffer SourceScratch {
#else
layout(std430, binding = 9) readonly restrict buffer SourceScratch {
#endif
    uvec2 rows[];
} scratch;

#elif defined(LUMI_SCRATCH_LIGHT_MEASUREMENTS)

// prepare2 through prepare2_b measure the retained sources and face slots.
// PRIM_END + 6 * MAX_SCENE_LIGHTS fits in TOTAL_VOXELS.
layout(std430,binding = 9) restrict buffer EmissionScratch {
    uvec2 records[];
} emitScratch;

#elif defined(LUMI_SCRATCH_CELL_BOUNDS)

#if defined(STAGE_VOXEL_CELL_BOUNDS)
layout(std430, binding = 9) writeonly restrict buffer VoxelCellBounds {
#else
layout(std430, binding = 9) readonly restrict buffer VoxelCellBounds {
#endif
    // CELL_PRIMITIVES: bounds, with packet/primitive head in x's low 21 bits.
    // CELL_UNIFORM_CUBE: face descriptor and tint/sky. The cases are disjoint.
    // One 8-byte record per cell, then optional packets in the same units.
    // An unsized array avoids linking a multi-million-element fixed prefix.
    uvec2 records[];
} voxelCellBounds;

#else
#error Missing scene scratch view
#endif
