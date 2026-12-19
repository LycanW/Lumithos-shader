#ifndef LIB_VOXEL_CLASSIFICATION_GLSL
#define LIB_VOXEL_CLASSIFICATION_GLSL

#define STAGE_VOXEL_GRID_WRITE
#include "/lib/Resources.glsl"

#include "/fx/lib/VoxelOccupancy.glsl"

// Return the terrain list head from the same surface read used for classification.
// Empty cells, entity-only cells and simple cubes have no terrain list.
uint classifyVoxel(ivec3 v) {
    uint brickIndex = voxelBrickIndex(v >> 2);
    uint box = boxes[brickIndex];
    if (box != 0u) {
        if ((box & BRICK_REUSE) == 0u) imageStore(voxelGridImg, v, uvec4(box));
        return PRIM_END;
    }

    uvec4 state = prevMask[brickIndex];
    uint bit = uint((v.x & 3) + 4 * (v.y & 3) + 16 * (v.z & 3));
    if ((state[bit >> 5u] & (1u << (bit & 31u))) == 0u) {
        // Empty voxels are not cleared in begin. A matching occupancy mask
        // implies exactly the same clipped box, independent of camera pose.
        if (state.z == 0u) {
            uint localBox = expandBox(v & 3, state.xy);
            imageStore(voxelGridImg, v, uvec4(localBox << 3u));
        }
        return PRIM_END;
    }
    // The combined mask already proves terrain except where an entity is present.
    uint terrain = CELL_TERRAIN;
    bool entity = false;
#ifdef ENTITY_REFLECTIONS_ENABLED
    entity = state.w != 0u && ENTITY_HEAD(voxelLinearIndex(v)) != PRIM_END;
    if (entity) terrain = imageLoad(voxelGridImg, v).r & CELL_TERRAIN;
#endif
    uint first = PRIM_END;
    bool solid = false;
    if (terrain != 0u) {
        SurfaceVoxel surface = readSurface(voxelLinearIndex(v));
        solid = hasOpaqueCubeFaces(surface);
        first = surface.primHead;
    }
    uint cell = terrain | (solid ? CELL_OPAQUE_CUBE : 0u) | (entity ? CELL_ENTITY : 0u);
    imageStore(voxelGridImg, v, uvec4(cell));
    return first;
}

#endif
