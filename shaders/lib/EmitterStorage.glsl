#ifndef LIB_EMITTERSTORAGE_GLSL
#define LIB_EMITTERSTORAGE_GLSL

struct SceneLight {
    vec4 posAndPower;  // xyz: voxel-space emitter center, w: block emission level (0..1)
    vec4 colorAndMeta; // rgb: linear rich emitter color, w: packed emitter voxel flags/radius
};

// Cover exactly the primitive prefix used by bounds and indirect emitter attribution.
const int EMITTER_TRIANGLE_LIMIT = TERRAIN_TRACE_MAX_PRIMITIVES;
const uint EMITTER_ATLAS_TAIL_BASE = (MAX_SCENE_LIGHTS * uint(EMITTER_TRIANGLE_LIMIT)) / 2u;

// Unified Emitter & Direct-Light SSBO (binding 3, 12,823,904 B):
//   [0..15]          16 B     : buildGroups (indirect.prepare1_c/d = 3 0)
//   [16..31]         16 B     : atlasLayout (atlas dimensions and integral cell size)
//   [32..240991]    240,960 B : lightCount, cellCount[76], cellLights[19200], lights[4096], shapes[4096]
//   [240992..]      tail[]    : emitter triangles (524,288 uvec4s) + emitter atlas sums (262,144 uvec4s)
layout(std430, binding = 3) coherent buffer LightListBuffer {
    uvec4 buildGroups;
    ivec4 atlasLayout;
    uint lightCount;
    uint hasMaterialLight; // Nonzero if this frame registered a material-only cube emitter.
    uint pad1;
    uint pad2;
    uint cellCount[76];                                 // 5x3x5 = 75 macro-cells (32^3 voxels each) + 1 pad
    uint cellLights[LIGHT_CELL_TOTAL * LIGHT_CELL_CAP]; // O(1) flat light indices per macro-cell
    SceneLight lights[MAX_SCENE_LIGHTS];                // 4096 * 32B
    uvec2 shapes[MAX_SCENE_LIGHTS];                     // Cube face mask, or triangle count and total area.
    uvec4 tail[];                                       // Emitter triangles + summed-area atlas table.
} lightList;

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
    if (slot < LIGHT_CELL_TOTAL) lightList.cellCount[slot] = 0u;
}

uint emitterCellId(ivec3 cell) {
    return uint(cell.x + LIGHT_CELL_XZ * (cell.z + LIGHT_CELL_XZ * cell.y));
}

uint emitterCellBase(uint id) {
    return id * LIGHT_CELL_CAP;
}

#endif
