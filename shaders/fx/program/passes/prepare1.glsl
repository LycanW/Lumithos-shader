#define STAGE_SUPER_WRITE
#include "/lib/Resources.glsl"
layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;
const ivec3 workGroups = ivec3(10, 6, 10);
#include "/fx/lib/VoxelOccupancy.glsl"
shared uint bits[2];
shared uint hasTerrain;
shared uint reuse;
void main() {
    uint i = gl_LocalInvocationIndex;
    if (i < 2u) bits[i] = 0u;
    if (i == 0u) {
        hasTerrain = 0u;
    }
    barrier();
    ivec3 b = ivec3(gl_GlobalInvocationID);
    bool filled = texelFetch(brickOccTex, b, 0).r != 0u;
    if (filled) atomicOr(hasTerrain, 1u);
#ifdef ENTITY_REFLECTIONS_ENABLED
    filled = filled || entityBrickOccupied(voxelBrickIndex(b));
#endif
    if (filled) atomicOr(bits[i >> 5u], 1u << (i & 31u));
    barrier();
    uvec2 occ = uvec2(bits[0], bits[1]);
    uvec3 g = gl_WorkGroupID;
    // Headers follow work-group order (X, Y, Z).
    uint row = g.x + uint(SUPER_RES_XZ) * (g.y + uint(SUPER_RES_Y) * g.z);
    bool mixed = any(notEqual(occ, uvec2(0))) && any(notEqual(occ, uvec2(~0u)));
    if (i == 0u) {
        imageStore(superOccImg, ivec3(g), uvec4(hasTerrain));
        uvec4 prev = headers[row];
        reuse = uint(prev.z == 0x41414446u && all(equal(prev.xy, occ)) && frameCounter != 0);
        headers[row] = uvec4(occ, 0x41414446u, reuse + 2u * uint(mixed));
    }
    barrier();
    if (!mixed) return;
    if (reuse != 0u) return;
    if (!filled) {
        uint addr = voxelBrickIndex(b);
        uint box = expandBox(ivec3(gl_LocalInvocationID), occ);
        boxes[addr] = box;
    }
}
