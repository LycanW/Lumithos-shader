#ifndef LIB_EMITTER_STORAGE_GLSL
#define LIB_EMITTER_STORAGE_GLSL

struct SceneLight {
    vec4 posAndPower;  // xyz: voxel-space emitter center, w: block emission level (0..1)
    vec4 colorAndMeta; // rgb: linear rich emitter color, w: packed emitter voxel flags/radius
};

// Cover exactly the primitive prefix used by bounds and indirect emitter attribution.
const int EMITTER_TRIANGLE_LIMIT = TERRAIN_TRACE_MAX_PRIMITIVES;
const uint EMITTER_ATLAS_TAIL_BASE = (MAX_SCENE_LIGHTS * uint(EMITTER_TRIANGLE_LIMIT)) / 2u;

// Binding 3, std430: dispatch at 0, atlas layout at 16, counters at 32.
// Cells at 40, pending at 640, indices at 17024, lights at 33408,
// shapes at 164480, triangle/atlas tail at 197248. Total 12,780,160 bytes.
layout(std430, binding = 3) coherent buffer LightListBuffer {
    uvec4 buildGroups;
    ivec4 atlasLayout;
    uint lightCount;
    uint hasMaterialLight; // Nonzero if this frame registered a material-only cube emitter.
    uvec2 cells[LIGHT_CELL_TOTAL];   // x = compact base, y = accepted count
    uint pending[MAX_SCENE_LIGHTS]; // one cell/rank pair per candidate, zero if rejected
    uint cellLights[MAX_SCENE_LIGHTS];
    SceneLight lights[MAX_SCENE_LIGHTS];                // 4096 * 32B
    uvec2 shapes[MAX_SCENE_LIGHTS];                     // Cube face mask, or triangle count and total area.
    uvec4 tail[];                                       // Emitter triangles + summed-area atlas table.
} lightList;

void writeEmitterLight(uint index, vec3 position, float strength, vec3 color, float radius) {
    lightList.lights[index].posAndPower = vec4(position, strength);
    lightList.lights[index].colorAndMeta = vec4(color, radius);
}

uvec2 emitterTriangleRead(uint index) {
    uvec4 pair = lightList.tail[index >> 1u];
    return (index & 1u) == 0u ? pair.xy : pair.zw;
}

void emitterTriangleWrite(uint index, uvec2 value) {
    if ((index & 1u) == 0u) lightList.tail[index >> 1u].xy = value;
    else                    lightList.tail[index >> 1u].zw = value;
}

uint emitterCandidateCount() {
    return min(lightList.lightCount, MAX_SCENE_LIGHTS);
}

bool hasEmitterCandidates() {
    return lightList.lightCount != 0u;
}

void resetEmitterIndex(uint slot) {
    if (slot == 0u) {
        lightList.lightCount = 0u;
        lightList.hasMaterialLight = 0u;
    }
    if (slot < LIGHT_CELL_TOTAL) lightList.cells[slot] = uvec2(0u);
}

uint emitterCellId(ivec3 cell) {
    return uint(cell.x + LIGHT_CELL_XZ * (cell.z + LIGHT_CELL_XZ * cell.y));
}

// The 21-bit primitive head leaves 11 bits. Use two spare tint flags
// for the rest of the one-based global index. Bit 28 belongs to capture.
uvec2 encodeEmitterReference(uint index) {
    uint ref = index + 1u;
    return uvec2(ref << 21u, (ref >> 11u) << 30u);
}

uint emitterReference(uint address) {
    uint lo = surfacePool.surfaces[address].primHead >> 21u;
    uint hi = surfacePool.surfaces[address].tintAndSky >> 30u;
    return (hi << 11u) | lo;
}

// prepare2 records the local rank before the compact bases are known.
// Zero is reserved for candidates that failed material/geometry filtering.
uint emitterTicket(uint id, uint rank) {
    return ((id + 1u) << 16u) | rank;
}

uvec2 decodeEmitterTicket(uint ticket) {
    return uvec2((ticket >> 16u) - 1u, ticket & 0xffffu);
}

#endif
