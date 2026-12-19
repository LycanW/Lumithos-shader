#ifndef LIB_VOXEL_TRACE_BOUNDS_GLSL
#define LIB_VOXEL_TRACE_BOUNDS_GLSL

uvec2 packVoxelPrimitiveBounds(vec3 low, vec3 high) {
    if (any(lessThan(low, vec3(-2.0))) || any(greaterThan(high, vec3(2.0)))) return uvec2(0u);
    uvec3 lo = uvec3(floor((low + 2.0) * 31.0));
    uvec3 hi = uvec3(ceil((high + 2.0) * 31.0));
    uint upper = ((hi.y >> 4u) | (hi.z << 3u)) << 21u;
    uint lower = lo.x | (lo.y << 7u) | (lo.z << 14u) | (hi.x << 21u) | (hi.y << 28u);
    return uvec2(0x80000000u | upper, lower);
}

bool rayMissesVoxelCellBounds(uvec2 bounds, vec3 origin, vec3 inverseDirection, float limit) {
    if ((bounds.x & 0x80000000u) == 0u) return false;
    uvec3 low = uvec3(bounds.y, bounds.y >> 7u, bounds.y >> 14u) & 127u;
    uvec3 high = uvec3(bounds.y >> 21u, (bounds.y >> 28u) | ((bounds.x >> 21u) << 4u), bounds.x >> 24u) & 127u;
    vec3 first = (vec3(low) * (1.0 / 31.0) - 2.002 - origin) * inverseDirection;
    vec3 last = (vec3(high) * (1.0 / 31.0) - 1.998 - origin) * inverseDirection;
    float nearHit = maxOf(min(first, last));
    float farHit = minOf(max(first, last));
    return farHit < 0.0 || nearHit > limit + 0.002 || nearHit > farHit;
}

#endif
