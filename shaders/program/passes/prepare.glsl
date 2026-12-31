
// Pass: Build Level-1 4x4x4 brick occupancy (40 x 24 x 40) from voxelGridTex.
#define STAGE_BRICK_WRITE
#include "/program/IrisBindings.glsl"

layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;
const ivec3 workGroups = ivec3(10, 6, 10); // exact 40 x 24 x 40 bricks

#include "/lib/scene/VoxelOccupancy.glsl"

shared uint regionBits[2];
shared uint terrainPresent;

// Bit i in the two mask words addresses cells two layers apart.
ivec3 brickPairOffset(int i) {
    return ivec3(i & 3, (i >> 2) & 3, i >> 4);
}

void main() {
    ivec3 brick = ivec3(gl_GlobalInvocationID.xyz);
    // One group covers exactly one 16^3 region, including at grid edges.
    uint lane = gl_LocalInvocationIndex;
    if (lane < 2u) regionBits[lane] = 0u;
    if (lane == 0u) terrainPresent = 0u;
    barrier();

    ivec3 base = brick << 2;
    uint id = voxelBrickIndex(brick);
    #ifdef TRACK2_PACKET_BOUNDS
        if (id == 0u) primPool.packetCount = 0u;
    #endif
    #ifdef TRACK2_CUTOUT_BOUNDS
        if (id < 2048u) spriteBounds[id] = uvec2(0u);
    #endif
    uvec2 mask = uvec2(0u);
    for (int i = 0; i < 32; ++i) {
        ivec3 p = base + brickPairOffset(i);
        uvec2 pair = uvec2(texelFetch(voxelGridTex, p, 0).r, texelFetch(voxelGridTex, p + ivec3(0, 0, 2), 0).r);
        mask |= (pair & CELL_TERRAIN) << uint(i);
    }
    uint occ = uint(any(notEqual(mask, uvec2(0u))));
    bool entities = false;
#ifdef ENTITY_REFLECTIONS_ENABLED
    entities = entityBrickOccupied(id);
    if (entities) {
        for (int i = 0; i < 32; ++i) {
            ivec3 p = base + brickPairOffset(i);
            uint slot = voxelLinearIndex(p);
            uvec2 pair = uvec2(ENTITY_HEAD(slot), ENTITY_HEAD(slot + 2u * uint(VOXEL_RES_XZ)));
            mask |= uvec2(notEqual(pair, uvec2(PRIM_END))) << uint(i);
        }
    }
#endif
    bool same = all(equal(prevMask[id].xy, mask)) && frameCounter != 0;
    prevMask[id] = uvec4(mask, uint(same), uint(entities));
    imageStore(brickOccImg, brick, uvec4(occ));

    // Keep terrain-only occupancy for begin. Empty-space bounds must also
    // include entities, even when the enclosing terrain region is empty.
    if (occ != 0u) atomicOr(terrainPresent, 1u);
    if (any(notEqual(mask, uvec2(0u))))
        atomicOr(regionBits[lane >> 5u], 1u << (lane & 31u));
    barrier();
    if (lane == 0u) {
        uint index = voxelNodeIndex(ivec3(gl_WorkGroupID), SUPER_RES_XZ);
        uvec2 bits = uvec2(regionBits[0], regionBits[1]);
        bool reuse = frameCounter != 0 && all(equal(headers[index].xy, bits));
        headers[index] = uvec4(bits, terrainPresent, uint(reuse));
    }
}
