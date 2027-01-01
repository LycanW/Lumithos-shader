// Binding 9 is one arena with four non-overlapping lifetimes. Each owner
// requests its view once from its guarded header. Reject concurrent views.
#ifdef LUMI_SCENE_SCRATCH_BOUND
#error Conflicting uses of scene scratch (binding 9)
#endif
#define LUMI_SCENE_SCRATCH_BOUND

#if defined(LUMI_SCRATCH_TERRAIN)

// begin clears the directory, Shadow emits corners and shadowcomp joins
// scattered faces. The contents die before source selection reuses the arena.
layout(std430, binding = 9) coherent restrict buffer TerrainScratch {
    uint cornerCount;
    uint pageCount;
    uint incomplete;
    uint conflicts;
    uvec4 rows[];
} terrainScratch;
const uint TERRAIN_PAGES = 65536u;
const uint TERRAIN_BUCKETS = 262144u;
const uint TERRAIN_START = TERRAIN_PAGES + TERRAIN_BUCKETS / 4u;

#elif defined(LUMI_SCRATCH_SOURCE_ROWS)

// shadowcomp1 selects source IDs, shadowcomp2 publishes spatial aliases.
#ifdef SELECT_SCENE_SOURCES
layout(std430, binding = 9) coherent volatile restrict buffer SourceScratch {
#else
layout(std430, binding = 9) readonly restrict buffer SourceScratch {
#endif
    uvec2 rows[];
} scratch;

#elif defined(LUMI_SCRATCH_LIGHT_MEASUREMENTS)

// prepare1_b expands coarse claims into sorted slots. prepare1_c replaces
// a slot with the index of its first measured surface. CDF publication
// consumes this list before prepare2_d starts building trace bounds.
layout(std430,binding = 9) restrict buffer EmissionScratch {
    uint words[];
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
