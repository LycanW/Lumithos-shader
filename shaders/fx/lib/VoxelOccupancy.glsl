layout(std430, binding = 4) restrict buffer AADFData {
    // Per 16^3 region: combined brick mask, terrain presence, mask reuse.
    uvec4 headers[VOXEL_SUPER_COUNT];
    // Per 4^3 brick: 0 = classify, otherwise an empty R16UI descriptor
    // with an optional bit 16 when the whole brick already holds that value.
    uint boxes[VOXEL_BRICK_COUNT];
    uvec4 prevMask[VOXEL_BRICK_COUNT];
#ifdef TRACK2_CUTOUT_BOUNDS
    uvec2 spriteBounds[2048]; // key, four inward margins; temporary between prepare and prepare1_a
#endif
};
const uint BRICK_REUSE = 1u << 16u;

#ifdef ENTITY_REFLECTIONS_ENABLED
bool entityBrickOccupied(uint brick) {
    return (ENTITY_BRICK_BITS(voxelOccupancyWord(brick)) & voxelOccupancyMask(brick)) != 0u;
}
#endif

// Cartesian product of inclusive x,y,z ranges in a 4x4x4 mask.
bool clearBox(ivec3 lo, ivec3 hi, uvec2 occ) {
    ivec3 spans = ((ivec3(2) << hi) - (ivec3(1) << lo));
    uint xy =
        (uint(spans.x) * 0x11111111u) & (0x00010001u * ((uint(spans.y) & 1u) * 15u + (uint(spans.y) & 2u) * 120u +
                                                        (uint(spans.y) & 4u) * 960u + (uint(spans.y) & 8u) * 7680u));
    uvec2 z = (uvec2(spans.z) >> uvec2(0, 2)) & 3u;
    uvec2 slabs = (z & 1u) * 65535u | ((z >> 1u) * 0xffff0000u);
    return all(equal(occ & xy & slabs, uvec2(0u)));
}
uint expandBox(ivec3 p, uvec2 occ) {
    ivec3 lo = p, hi = p;
    for (int axis = 0; axis < 3; axis++) {
        for (int k = 0; k < 3; k++) {
            if (lo[axis] == 0) break;
            ivec3 a = lo;
            a[axis]--;
            if (!clearBox(a, hi, occ)) break;
            lo = a;
        }
        for (int k = 0; k < 3; k++) {
            if (hi[axis] == 3) break;
            ivec3 b = hi;
            b[axis]++;
            if (!clearBox(lo, b, occ)) break;
            hi = b;
        }
    }
    return uint(lo.x | (lo.y << 2) | (lo.z << 4) | (hi.x << 6) | (hi.y << 8) | (hi.z << 10));
}
