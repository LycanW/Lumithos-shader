#ifndef LUMI_SCENE_COVERAGE_GLSL
#define LUMI_SCENE_COVERAGE_GLSL

// The same interval and separating axes drive reservation and publication.
// Only the coordinate perpendicular to a grid plane needs a side convention.
const float SCENE_GRID_EPS = 0.00003125;
const uint SOURCE_CELL = 0x003fffffu;
const uint SOURCE_PAIR = 0x00400000u;
const uint SOURCE_SECOND = 0x00800000u;
const uint SOURCE_INVALID = 0xffffffffu;
const uint SOURCE_ORDERED_TERRAIN = 1u;
const uint SOURCE_ORDERED_ENTITIES = 2u;
const uint SOURCE_ORDERED_FACES = 4u;
const uint SOURCE_STAGING_TERRAIN = 1u;
const uint SOURCE_STAGING_ENTITIES = 2u;
const uint SOURCE_STAGING_PATCH = 4u;
const uint SOURCE_STAGING_WIDE = 8u;
const uint SOURCE_STAGING_FACE = 16u;
const uint SOURCE_STAGING_CORNERS = 32u;
const uint SOURCE_STAGING_PAGES = 64u;
const uint SOURCE_INCOMPLETE_FACE = 128u;

struct SourceBox {
    ivec3 lo;
    ivec3 hi;
};

vec3 snapGridPlane(vec3 v) {
    vec3 integral = round(v);
    return mix(v, integral, lessThan(abs(v - integral), vec3(SCENE_GRID_EPS)));
}

SourceBox sourceBox(vec3 a, vec3 e1, vec3 e2) {
    vec3 lo = snapGridPlane(min(a, min(a + e1, a + e2)));
    vec3 hi = snapGridPlane(max(a, max(a + e1, a + e2)));
    vec3 first = floor(lo);
    vec3 last = ceil(hi) - 1.0;
    vec3 side = first - vec3(greaterThan(cross(e1, e2), vec3(0.0)));
    bvec3 plane = lessThan(last, first);
    const ivec3 grid = ivec3(VOXEL_RES_XZ, VOXEL_RES_Y, VOXEL_RES_XZ);
    return SourceBox(max(ivec3(mix(first, side, plane)), ivec3(0)),
                     min(ivec3(mix(last, side, plane)), grid - 1));
}

// A triangle vs an axis-aligned cell. The Cartesian axes were tested by
// sourceBox. Rejecting any one of the remaining ten axes is sufficient.
bool edgeSeparatesCell(vec3 p, vec3 edge, vec3 opposite) {
    vec3 a = edge.yzx * p.zxy - edge.zxy * p.yzx;
    vec3 b = edge.yzx * opposite.zxy - edge.zxy * opposite.yzx;
    vec3 r = (abs(edge.yzx) + abs(edge.zxy)) * (0.5 + SCENE_GRID_EPS);
    return any(greaterThan(min(a, b), r)) || any(lessThan(max(a, b), -r));
}

bool sourceOverlapsCell(ivec3 cell, vec3 a, vec3 e1, vec3 e2) {
    vec3 p = a - (vec3(cell) + 0.5);
    vec3 n = cross(e1, e2);
    if (abs(dot(p, n)) > dot(abs(n), vec3(0.5 + SCENE_GRID_EPS))) return false;
    return !edgeSeparatesCell(p, e1, p + e2)
        && !edgeSeparatesCell(p, e2, p + e1)
        && !edgeSeparatesCell(p + e1, e2 - e1, p);
}

uint sourceCoverage(vec3 a, vec3 e1, vec3 e2, out uint first) {
    SourceBox b = sourceBox(a, e1, e2);
    if (any(greaterThan(b.lo, b.hi))) return 0u;
    first = voxelLinearIndex(b.lo);
    if (b.lo == b.hi) return 1u;
    uint count = 0u;
    for (int y = b.lo.y; y <= b.hi.y; ++y)
    for (int z = b.lo.z; z <= b.hi.z; ++z)
    for (int x = b.lo.x; x <= b.hi.x; ++x) {
        ivec3 c = ivec3(x, y, z);
        if (!sourceOverlapsCell(c, a, e1, e2)) continue;
        if (count == 0u) first = voxelLinearIndex(c);
        ++count;
    }
    return count;
}

// Boundary ownership is a property of the link. Interior axes use
// [lo,hi); outer endpoints also accept the boundary of the source.
uint sourceBoundaries(ivec3 cell, SourceBox b) {
    uvec3 lo = uvec3(equal(cell,b.lo));
    uvec3 hi = uvec3(equal(cell,b.hi));
    return lo.x | (lo.y << 1u) | (lo.z << 2u)
         | (hi.x << 3u) | (hi.y << 4u) | (hi.z << 5u);
}

bool ownsSourceHit(uint bits, ivec3 cell, vec3 p) {
    vec3 local = p - vec3(cell);
    uvec3 lo = uvec3(lessThan(local,vec3(0.0)));
    uvec3 hi = uvec3(greaterThanEqual(local,vec3(1.0)));
    uint outside = lo.x | (lo.y << 1u) | (lo.z << 2u)
                 | (hi.x << 3u) | (hi.y << 4u) | (hi.z << 5u);
    return (outside & ~bits) == 0u;
}

// Before publication shared sources have no cell boundaries yet. Use
// those low bits for the link count (at most TOTAL_VOXELS, 22 bits).
// The primary keeps the exact grid origin until all links can be placed.
uint sourceLinks(uint bits) {
    return sharedGeometry(bits) ? bits & SOURCE_CELL : 1u;
}

uint sourceFlags(uint bits) {
    return sharedGeometry(bits) ? bits & ~SOURCE_CELL : bits;
}

uvec3 localSourceOrigin(vec3 origin, ivec3 cell) {
    return floatBitsToUint(origin - vec3(cell));
}
#endif
