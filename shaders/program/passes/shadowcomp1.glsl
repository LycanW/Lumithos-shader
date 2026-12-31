#define STAGE_VOXEL_GRID_WRITE
#define STAGE_ENTITY_PUBLISH
#include "/program/IrisBindings.glsl"
#include "/lib/scene/PrimitivePublication.glsl"

layout(local_size_x = 128) in;
const ivec3 workGroups = ivec3(128, 1, 1);

void main() {
    uint stride = gl_NumWorkGroups.x * gl_WorkGroupSize.x;
    uint t = terrainSources(), e = entitySources(), f = faceSources();
    uint modes = primPool.ordered;
    for (uint i = gl_GlobalInvocationID.x; i < t; i += stride)
        publishSource(i,false,0u,t,(modes & SOURCE_ORDERED_TERRAIN) != 0u);
#ifdef ENTITY_REFLECTIONS_ENABLED
    uint base = terrainPrimitiveCapacity();
    for (uint i = gl_GlobalInvocationID.x; i < e; i += stride)
        publishSource(base+i,true,base,e,(modes & SOURCE_ORDERED_ENTITIES) != 0u);
#endif
    for (uint i = gl_GlobalInvocationID.x; i < f; i += stride) {
        if ((modes & SOURCE_ORDERED_FACES) != 0u && scratch.rows[PRIM_END+i].y == SOURCE_INVALID) continue;
        uvec4 meta = FACE_DATA(i,2u);
        publishFace(meta.x & SOURCE_CELL,(meta.x >> 22u) & 7u,mappedFaceDesc(i,meta.y),meta.z & 0x1fffffffu);
    }
}
