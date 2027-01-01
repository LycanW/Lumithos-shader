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
    uint extendedFaces;
    uint wideSources;     // Requested wide terrain records, including overflow.
    uint terrainExtra;
    uint entityExtra;
    uint captureLoss;     // Physical input staging failed, distinct from final admission.
    uint ordered;         // Bit 0 terrain, 1 entity, 2 extended faces.
    uint refused;
    uint reservedTexels;
    uint publishedFaces;
    // Capture sets w at the first wide overflow. Selection replaces all four counts.
    uvec4 admitted;       // Published terrain nodes, entity nodes, texels, wide sources.
    uvec4 records[];
} primPool;

// Keep the std430 split layout without a multi-million-element fixed struct
// array, which makes Intel OpenGL link every program extremely slowly.
const uint PRIM_MATERIAL_BASE = 2u * PRIM_END;
#define PRIM_GEO(i)       primPool.records[2u * (i)]
#define PRIM_TRAVERSAL(i) primPool.records[2u * (i) + 1u]
#define PRIM_MATERIAL(i)  primPool.records[PRIM_MATERIAL_BASE + (i)]

// A full-face extension is two UV pairs plus metadata. Each wide source
// stores two float3 edges and three float2 UVs. The origin stays in geo.
// Reserve the entity tail independently of terrain in the same 9 MiB.
const uint FACE_RECORDS = 131072u;
const uint MAX_ENTITY_PRIMITIVES = 16384u;
const uint WIDE_STRIDE = 3u;
const uint WIDE_STORAGE_BYTES = 9u * 1024u * 1024u;
const uint WIDE_RECORDS = WIDE_STORAGE_BYTES / (16u * WIDE_STRIDE) - MAX_ENTITY_PRIMITIVES;
const uint FACE_BASE = 3u * PRIM_END;
const uint WIDE_BASE = FACE_BASE + 3u * FACE_RECORDS;
#define FACE_DATA(i, j) primPool.records[FACE_BASE + 3u * (i) + (j)]
#define WIDE_DATA(i, j) primPool.records[WIDE_BASE + WIDE_STRIDE * (i) + (j)]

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
