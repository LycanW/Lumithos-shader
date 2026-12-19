#define STAGE_SUPER_WRITE
#include "/lib/Resources.glsl"
#include "/fx/lib/VoxelOccupancy.glsl"

layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;
const ivec3 workGroups = ivec3(10, 6, 10);

shared uint occupiedScales;

// Each lane checks one 16^3 region of the aligned 64^3 parent.
// Partial parents at the positive grid boundary end at the grid face.
uint emptyRegionDescriptor(ivec3 region, bool emptyRegion) {
    if (gl_LocalInvocationIndex == 0u) occupiedScales = 0u;
    barrier();
    ivec3 other = (region & ~3) + ivec3(gl_LocalInvocationID);
    if (emptyRegion && all(lessThan(other, ivec3(SUPER_RES_XZ, SUPER_RES_Y, SUPER_RES_XZ)))) {
        uvec2 bits = headers[voxelNodeIndex(other, SUPER_RES_XZ)].xy;
        if (any(notEqual(bits, uvec2(0u)))) {
            bool same32 = all(equal(other >> 1, region >> 1));
            atomicOr(occupiedScales, same32 ? 3u : 1u);
        }
    }
    barrier();
    return occupiedScales == 0u ? EMPTY_CUBE_64 :
           occupiedScales == 1u ? EMPTY_CUBE_32 : EMPTY_CUBE_16;
}

void main() {
    ivec3 region = ivec3(gl_WorkGroupID);
    uvec4 header = headers[voxelNodeIndex(region, SUPER_RES_XZ)];
    uint lane = gl_LocalInvocationIndex;
    if (lane == 0u) imageStore(superOccImg, region, uvec4(header.z));

    uint brick = voxelBrickIndex(ivec3(gl_GlobalInvocationID));
    uint previous = boxes[brick] & 0xffffu;
    // Neighbours may invalidate a large jump even if this region is unchanged.
    bool emptyRegion = all(equal(header.xy, uvec2(0u)));
    uint cube = emptyRegionDescriptor(region, emptyRegion);
    uint next = 0u;
    if (emptyRegion) {
        next = cube;
    } else if ((header[lane >> 5u] & (1u << (lane & 31u))) == 0u) {
        next = header.w != 0u ? previous :
               (0x8000u | (expandBox(ivec3(gl_LocalInvocationID), header.xy) << 3u));
    }
    bool reuse = next != 0u && next == previous && frameCounter != 0;
    boxes[brick] = next | (reuse ? BRICK_REUSE : 0u);
}
