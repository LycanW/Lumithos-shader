#ifndef LIB_VOXEL_PRIMITIVE_POOL_GLSL
#define LIB_VOXEL_PRIMITIVE_POOL_GLSL

// ---- Track 2: Non-Cube Compact Primitive Pool (48 bytes/prim) ----
struct ScenePrim {
    uvec4 geo;       // Packed p0, e1 and e2.xy.
    uvec4 traversal; // Packed e2.z, next, group link, group bounds or entity patch.
    uvec4 material;  // Packed UVs followed by tint, emission and flags.
};

layout(std430, binding = 1) REFLECTION_GEOMETRY_ACCESS buffer PrimPoolBuffer {
    uint primCount;
    uint entityPrimCount;
    uint packetCount;  // Reset by prepare, used only to allocate terrain packets.
    uint pad2;
    uvec4 records[];
} primPool;

// Keep the std430 split layout without a multi-million-element fixed struct
// array, which makes Intel OpenGL link every program extremely slowly.
const uint PRIM_MATERIAL_BASE = 2u * PRIM_END;
#define PRIM_GEO(i)       primPool.records[2u * (i)]
#define PRIM_TRAVERSAL(i) primPool.records[2u * (i) + 1u]
#define PRIM_MATERIAL(i)  primPool.records[PRIM_MATERIAL_BASE + (i)]

uint primitiveCapacity() {
    int available = primPool.records.length() - int(PRIM_MATERIAL_BASE);
    return uint(clamp(available, 0, int(PRIM_END)));
}

ScenePrim readScenePrimitive(uint index) {
    return ScenePrim(PRIM_GEO(index), PRIM_TRAVERSAL(index), PRIM_MATERIAL(index));
}

#ifndef LUMI_READONLY_REFLECTION_GEOMETRY
void writeScenePrimitive(uint index, ScenePrim primitive) {
    PRIM_GEO(index) = primitive.geo;
    PRIM_TRAVERSAL(index) = primitive.traversal;
    PRIM_MATERIAL(index) = primitive.material;
}
#endif

#endif
