#ifndef LIB_EMITTER_STORAGE_GLSL
#define LIB_EMITTER_STORAGE_GLSL

#include "/lib/Resources.glsl"

struct SceneLight {
    vec4 posAndPower;  // xyz: voxel-space emitter center/centroid, w: local sampling reach [4..16]
    vec4 colorAndMeta; // rgb: linear emission color (vanilla unit-face or total integrated flux RGB), w: scalar flux (luma)
};

// Cover exactly the primitive prefix used by bounds and indirect emitter attribution.
const int EMITTER_TRIANGLE_LIMIT = TERRAIN_TRACE_MAX_PRIMITIVES;
const uint MAX_EMITTER_TRIANGLES = 131072u; // Compactly allocated across all genuinely emitting Track 2 triangles.
const int EMITTER_ATLAS_GRID = 512;

const uint EMITTER_CUBE = 0x80000000u;
const uint EMITTER_MATERIAL_BIT = 0x40000000u;
const uint EMITTER_INVALID_INDEX = 0xFFFFFFFFu;

// Binding 3. The emitter snapshot and grid scratch follow the atlas.
// buildGroups stays at byte 0 for indirect.prepare1_c / indirect.prepare1_d.
layout(std430, binding = 3) buffer LightListBuffer {
    uvec4 buildGroups;
    ivec4 atlasLayout;
    uint lightCount;
    uint hasMaterialLight; // Nonzero if this frame registered a material-only emitter.
    uint triCount;         // Compact bump allocator for emitterTris[].
    uint emitterRevision;  // changes only when the accepted world-space light set changes
    uvec4 cellMeta[LIGHT_CELL_TOTAL];       // x = compact base, y = count, z = floatBitsToUint(cellFlux), w = nonempty X mask by row
    uint pending[MAX_SCENE_LIGHTS];         // cell/rank ticket from prepare2, zero if rejected
    uint lightToCompact[MAX_SCENE_LIGHTS];  // rawIdx -> compact slot (or EMITTER_INVALID_INDEX)
    SceneLight lights[MAX_SCENE_LIGHTS];    // 4096 * 32B
    uvec4 shapes[MAX_SCENE_LIGHTS];         // cube: (flags|faceMask, fluxBits, packedFaceWeights, avgEmitBits)
                                            // tri:  (triCount, triStart, fluxBits, totalAreaBits)
    vec4 compactLights[MAX_SCENE_LIGHTS];   // xyz = pos, w = uintBitsToFloat(packHalf2x16(flux, reach))
    float compactCdf[MAX_SCENE_LIGHTS];     // cell-local inclusive flux prefix sum
    uint compactRawIdx[MAX_SCENE_LIGHTS];   // compact slot -> rawIdx
    uint emitMacroMask[128];                // 64x64 coarse L1 bitmask over the 512x512 atlas grid (512 B)
    // Keep scalar state out of the arena. A constant tail[655360] access is
    // expensive to link in every program that checks emitter membership.
    uint emitterSetSize;
    uint membershipRevision;
    // Only variable-length tables use the arena. buildGroups stays at byte 0.
    uvec2 tail[];
} lightList;

const uint LIGHT_TAIL_TRIS_BASE  = 0u;
const uint LIGHT_TAIL_ATLAS_BASE = MAX_EMITTER_TRIANGLES; // each uvec4 atlas entry occupies 2 uvec2 slots
const uint LIGHT_TAIL_HISTORY_BASE = LIGHT_TAIL_ATLAS_BASE + 2u * uint(EMITTER_ATLAS_GRID * EMITTER_ATLAS_GRID);
const uint LIGHT_TAIL_GRID_BASE = LIGHT_TAIL_HISTORY_BASE + 2u * MAX_SCENE_LIGHTS;

#define EMITTER_TRI(i) lightList.tail[LIGHT_TAIL_TRIS_BASE + uint(i)]
#define EMITTER_SET_SIZE lightList.emitterSetSize
#define EMITTER_MEMBERSHIP_REVISION lightList.membershipRevision
#define EMITTER_HISTORY(i) lightList.tail[LIGHT_TAIL_HISTORY_BASE + 2u * uint(i)]
#define EMITTER_HISTORY_SHAPE(i) lightList.tail[LIGHT_TAIL_HISTORY_BASE + 2u * uint(i) + 1u]

void writeEmitterLight(uint index, vec3 position, float reach, vec3 color, float flux) {
    lightList.lights[index].posAndPower = vec4(position, reach);
    lightList.lights[index].colorAndMeta = vec4(color, flux);
}

vec4 unpackCompactLight(vec4 packedLight, out float flux, out float reach) {
    vec2 fr = unpackHalf2x16(floatBitsToUint(packedLight.w));
    flux = max(fr.x, 0.0);
    reach = fr.y;
    return packedLight;
}

uint emitterCandidateCount() {
    return min(lightList.lightCount, MAX_SCENE_LIGHTS);
}

bool hasActiveEmitters() {
    return EMITTER_SET_SIZE != 0u;
}

uint encodeWorldVoxelKey(ivec3 v) {
    uvec3 wb = uvec3(cameraPositionInt + v) & uvec3(1023u, 511u, 1023u);
    return 0x80000000u | wb.x | (wb.y << 10u) | (wb.z << 19u);
}

ivec3 decodeWorldVoxelKey(uint key) {
    int dx = (int(key & 1023u) - cameraPositionInt.x) & 1023;
    if (dx >= 512) dx -= 1024;
    int dy = (int((key >> 10u) & 511u) - cameraPositionInt.y) & 511;
    if (dy >= 256) dy -= 512;
    int dz = (int((key >> 19u) & 1023u) - cameraPositionInt.z) & 1023;
    if (dz >= 512) dz -= 1024;
    return ivec3(dx, dy, dz);
}

uint emitterWorldKey(uint index) {
    return encodeWorldVoxelKey(ivec3(floor(lightList.lights[index].posAndPower.xyz)));
}

// The grid uses location, flux and emitter geometry. Raw indices and triangle
// pool offsets can change even when the same lights are captured again.
uint packEmitterFluxReach(SceneLight light) {
    return packHalf2x16(vec2(clamp(light.colorAndMeta.w, 0.0, 60000.0), light.posAndPower.w));
}

uvec4 emitterGridRecord(uint index) {
    SceneLight light = lightList.lights[index];
    return uvec4(emitterWorldKey(index), packEmitterFluxReach(light) & 65535u,
                 lightList.shapes[index].x, packUnorm4x8(vec4(fract(light.posAndPower.xyz), 0.0)));
}

void resetEmitterIndex(uint slot) {
    if (slot == 0u) {
        lightList.lightCount = 0u;
        lightList.hasMaterialLight = 0u;
        lightList.triCount = 0u;
    }
    if (slot < LIGHT_CELL_TOTAL) lightList.cellMeta[slot] = uvec4(0u);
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
