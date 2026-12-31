#ifndef LIB_VOXEL_TRACE_BOUNDS_GLSL
#define LIB_VOXEL_TRACE_BOUNDS_GLSL

const uint VOXEL_BOUNDS_VALID = 0x80000000u;
const float VOXEL_BOUNDS_SCALE = 31.0;
const float VOXEL_BOUNDS_PAD = 0.002;

uvec2 packVoxelPrimitiveBounds(vec3 low, vec3 high) {
    // The last three 7-bit bins also cover small positive overhangs. Check
    // the quantized endpoint before it can spill into an adjacent field.
    if (any(lessThan(low, vec3(-2.0))) || any(greaterThan(high, vec3(2.1)))) return uvec2(0u);
    uvec3 lo = uvec3(floor((low + 2.0) * VOXEL_BOUNDS_SCALE));
    uvec3 hi = uvec3(ceil((high + 2.0) * VOXEL_BOUNDS_SCALE));
    if (lo.x == 127u || any(greaterThan(hi, uvec3(127u)))) return uvec2(0u);
    uint upper = ((hi.y >> 4u) | (hi.z << 3u)) << 21u;
    uint lower = lo.x | (lo.y << 7u) | (lo.z << 14u) | (hi.x << 21u) | (hi.y << 28u);
    return uvec2(VOXEL_BOUNDS_VALID | upper, lower);
}

// Cell tests subtract the cell from the ray origin. Group tests translate the
// box instead. Preserve that order at voxel boundaries.
vec2 voxelBoundsInterval(uvec2 bounds, vec3 cellOffset, vec3 origin, vec3 inverseDirection, float limit) {
    float end = limit + VOXEL_BOUNDS_PAD;
    if ((bounds.x & VOXEL_BOUNDS_VALID) == 0u) return vec2(0.0, end);
    uvec3 low = uvec3(bounds.y, bounds.y >> 7u, bounds.y >> 14u) & 127u;
    uvec3 high = uvec3(bounds.y >> 21u, (bounds.y >> 28u) | ((bounds.x >> 21u) << 4u), bounds.x >> 24u) & 127u;
    vec3 first = (cellOffset + vec3(low) * (1.0 / VOXEL_BOUNDS_SCALE) - (2.0 + VOXEL_BOUNDS_PAD) - origin) * inverseDirection;
    vec3 last = (cellOffset + vec3(high) * (1.0 / VOXEL_BOUNDS_SCALE) - (2.0 - VOXEL_BOUNDS_PAD) - origin) * inverseDirection;
    float nearHit = maxOf(min(first, last));
    float farHit = minOf(max(first, last));
    return vec2(max(nearHit, 0.0), min(farHit, end));
}

#endif
