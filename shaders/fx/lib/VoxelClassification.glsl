#ifndef LIB_VOXEL_CLASSIFICATION_GLSL
#define LIB_VOXEL_CLASSIFICATION_GLSL

#define STAGE_VOXEL_GRID_WRITE
#include "/lib/Resources.glsl"

#include "/fx/lib/VoxelOccupancy.glsl"

// Return the terrain list head from the same surface read used for classification.
// Empty cells, entity-only cells and simple cubes have no terrain list.
uint classifyVoxel(ivec3 v, out uint cell, out uvec2 cube) {
    cell = 0u;
    cube = uvec2(0u);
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
    cell = terrain | (entity ? CELL_ENTITY : 0u);
    if (terrain != 0u) {
        SurfaceVoxel surface = readSurface(voxelLinearIndex(v));
        first = surface.primHead;
        if (first != PRIM_END) cell |= CELL_PRIMITIVES;
        uint mask = 0u;
        uint firstFace = 0u, different = 0u;
        bool opaque = false;
        for (uint i = 0u; i < 6u; ++i) {
            uint desc = surface.face[i];
            mask |= uint(desc != 0u) << i;
            if (firstFace == 0u) firstFace = desc;
            if (desc != 0u) different |= desc ^ firstFace;
            opaque = opaque || (desc != 0u && !faceIsTranslucent(desc));
        }
        cell |= mask << CELL_FACE_SHIFT;
        if (opaque && first == PRIM_END) cell |= CELL_OPAQUE_CUBE;
        #ifdef STAGE_VOXEL_CELL_BOUNDS
        // For a pure cube every missing side resolves to another present
        // side. If all present descriptors agree, all six lookups agree.
        if (first == PRIM_END && firstFace != 0u && different == 0u) {
            cell |= CELL_UNIFORM_CUBE;
            cube = uvec2(firstFace, surface.tintAndSky);
        }
        #endif
    }
    // The bounds builder publishes nonempty lists with their final flags.
    if (first == PRIM_END) imageStore(voxelGridImg, v, uvec4(cell));
    return first;
}

#ifndef STAGE_VOXEL_CELL_BOUNDS
void classifyVoxel(ivec3 v) {
    uint cell;
    uvec2 unused;
    if (classifyVoxel(v, cell, unused) != PRIM_END) imageStore(voxelGridImg, v, uvec4(cell));
}
#endif

#endif
