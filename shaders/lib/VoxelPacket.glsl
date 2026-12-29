#ifndef LIB_VOXEL_PACKET_GLSL
#define LIB_VOXEL_PACKET_GLSL

// The top bit of each byte is reserved for a borrow-free interval test.
const uint PACKET_HIGH_BITS = 0x80808080u;
const uint PACKET_SPLAT = 0x01010101u;

// 48 bytes per packet: lower.xyz + next, upper.xyz + active mask, four
// primitive indices. Index reads stay behind the projected bounds test.
const uint PACKET_RECORDS = 6u;
uint packetBase(uint packet) {
    return TOTAL_VOXELS + packet * PACKET_RECORDS;
}

#define PACKET_PRIMITIVE(packet, lane) voxelCellBounds.records[packetBase(packet) + 4u + ((lane) >> 1u)][(lane) & 1u]

// A cell with crossed cards gets two diagonal axes. This is just an affine
// projection for rejection; neither intersection coordinates nor UVs change.
vec3 packetProject(vec3 p, uint basis) {
    if (basis == 0u) return p;
    vec3 q = basis == 1u ? p.yzx : (basis == 2u ? p.zxy : p);
    return vec3(0.5 * (q.x + q.y), 0.5 * (q.x - q.y + 1.0), q.z);
}

// Use the same monotone quantizer on both intervals. Clamping collapses
// overhangs into their end bins, so it can add candidates, never hide one.
uvec3 packetQuantize(vec3 p) {
    return uvec3(clamp(p * 112.0 + 7.5, 0.0, 127.0));
}

#ifdef STAGE_VOXEL_CELL_BOUNDS
uint packetCapacity() {
    return min((uint(voxelCellBounds.records.length()) - TOTAL_VOXELS) / PACKET_RECORDS, PRIM_END);
}

void storePacketBounds(uint packet, uvec4 lower, uvec4 upper) {
    uint base = packetBase(packet);
    voxelCellBounds.records[base] = lower.xy;
    voxelCellBounds.records[base + 1u] = lower.zw;
    voxelCellBounds.records[base + 2u] = upper.xy;
    voxelCellBounds.records[base + 3u] = upper.zw;
}

uint packetBasis(uvec4 geo, uint edgeZ) {
    // Compare the products in the captured lattice. A fused multiply-add
    // can give a tiny nonzero cross component on an exactly diagonal card.
    ivec3 e1 = ivec3(geo.y, geo.z << 16u, geo.z) >> 16;
    ivec3 e2 = ivec3(geo.w << 16u, geo.w, edgeZ << 16u) >> 16;
    bvec3 flatAxis = equal(e1.yzx * e2.zxy, e1.zxy * e2.yzx);
    if (flatAxis.x && !flatAxis.y && !flatAxis.z) return 1u;
    if (flatAxis.y && !flatAxis.z && !flatAxis.x) return 2u;
    if (flatAxis.z && !flatAxis.x && !flatAxis.y) return 3u;
    return 0u;
}

void addPacketBounds(vec3 p0, vec3 e1, vec3 e2, bool fourth, uint basis,
                     uint shift, inout uvec3 lower, inout uvec3 upper) {
    vec3 a = packetProject(p0, basis);
    vec3 b = packetProject(p0 + e1, basis);
    vec3 c = packetProject(p0 + e2, basis);
    vec3 d = fourth ? packetProject(p0 + e2 - e1, basis) : a;
    vec3 lo = min(min(a, b), min(c, d));
    vec3 hi = max(max(a, b), max(c, d));
    lower |= packetQuantize(lo - VOXEL_BOUNDS_PAD) << shift;
    upper |= packetQuantize(hi + VOXEL_BOUNDS_PAD) << shift;
}
#else
struct PacketQuery {
    uvec3 lower;
    uvec3 upper;
};

PacketQuery packetRay(vec3 origin, vec3 direction, vec2 interval, uint cell) {
    uint basis = (cell >> CELL_BASIS_SHIFT) & 3u;
    // Clip to the whole primitive box, not to the DDA entry. A captured
    // overhang may legitimately hit before the ray enters its owning voxel.
    vec3 a = packetProject(origin + direction * interval.x, basis);
    vec3 b = packetProject(origin + direction * interval.y, basis);
    uvec3 lo = packetQuantize(min(a, b) - VOXEL_BOUNDS_PAD);
    uvec3 hi = packetQuantize(max(a, b) + VOXEL_BOUNDS_PAD);
    return PacketQuery(lo * PACKET_SPLAT, (hi * PACKET_SPLAT) | PACKET_HIGH_BITS);
}

// Tighten only the far end, and only for packets not visited yet. On the
// original axes each component is monotone in the sign of the DDA step.
void shortenPacketRay(inout PacketQuery query, vec3 point, ivec3 stepPos) {
    bvec3 positive = equal(stepPos, ivec3(1));
    vec3 pad = mix(vec3(-VOXEL_BOUNDS_PAD), vec3(VOXEL_BOUNDS_PAD), positive);
    uvec3 edge = packetQuantize(point + pad) * PACKET_SPLAT;
    uvec3 mask = -uvec3(stepPos);
    query.lower = (edge & ~mask) | (query.lower & mask);
    query.upper = (query.upper & ~mask) | ((edge | PACKET_HIGH_BITS) & mask);
}

uint packetCandidates(uint address, PacketQuery query, out uint next) {
    uint base = packetBase(address);
    uvec4 lo = uvec4(voxelCellBounds.records[base], voxelCellBounds.records[base + 1u]);
    uvec4 hi = uvec4(voxelCellBounds.records[base + 2u], voxelCellBounds.records[base + 3u]);
    next = lo.w;
    // Every minuend byte is >= 128 and every subtrahend byte is <= 127.
    // Its high bit survives exactly when the two 7-bit values are ordered.
    uvec3 pass = (query.upper - lo.xyz) & (hi.xyz - query.lower);
    return pass.x & pass.y & pass.z & hi.w;
}
#endif

#endif
