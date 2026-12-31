#ifndef LIB_DISTANT_BLOCK_LIGHT_GLSL
#define LIB_DISTANT_BLOCK_LIGHT_GLSL
#include "/lib/surface/Lightmap.glsl"
#include "/lib/scene/TerrainGrid.glsl"

#ifdef DISTANT_HORIZONS
// A tall LOD quad can carry one block-light value from end to end. Preserve
// the reported value and transfer measured bright samples to nearby faces.
uint lodLightHash(ivec3 cell) {
    uvec3 p = uvec3(cell);
    uint h = p.x * 0x8da6b343u ^ p.y * 0xd8163841u ^ p.z * 0xcb1ab31fu;
    return terrainHashMix(h);
}

uint lodLightSlot(uint h) { return h & (lodLightSlots - 1u); }
uint lodLightTag(uint h) { return h >> 15u; }
bool lodLightMatches(uint value, uint h) {
    return value != 0u && (value & 0x1ffffu) == lodLightTag(h);
}

void storeLodLight(vec3 worldPos, vec3 normal, uint level) {
    ivec3 block = worldBlockFromShifted(worldPos + cameraPositionFract - normal * 0.125);
    uvec3 local = uvec3(block & 7);
    ivec3 cell = block >> 3;
    uint h = lodLightHash(cell);
    // One atomic word keeps the brightest level, its position and the cell tag
    // together even if unrelated world cells collide in the table.
    uint location = local.x | (local.y << 3u) | (local.z << 6u);
    // 4 level bits, 9 position bits and 17 tag bits fit below the sign bit:
    // signed atomicMax preserves the same brightness and tie-break ordering.
    uint value = (level << 26u) | (location << 17u) | lodLightTag(h);
    uint previous = uint(atomicMax(LOD_LIGHT_SAMPLE(lodLightSlot(h)), int(value)));
    if (value <= previous || lodLightMatches(previous, h)) return;
    // Mark the 32-block regions within reach of this whole cell. An unlit
    // hillside then needs just one bit test, regardless of lights elsewhere.
    ivec3 low = (cell * 8 - 8) >> 5;
    ivec3 high = (cell * 8 + 15) >> 5;
    for (int z = low.z; z <= high.z; ++z) {
        for (int y = low.y; y <= high.y; ++y) {
            for (int x = low.x; x <= high.x; ++x) {
                uint bit = lodLightHash(ivec3(x, y, z)) & 65535u;
                atomicOr(LOD_LIGHT_REGION(bit >> 5u), int(1u << (bit & 31u)));
            }
        }
    }
}

float distantBlockLightAt(vec3 worldPos, vec3 normal, float reported) {
    vec3 nearBlock = worldPos + cameraPositionFract;
    ivec3 block = worldBlockFromShifted(nearBlock);
    uint bit = lodLightHash(block >> 5) & 65535u;
    if (reported >= 1.0 || (uint(LOD_LIGHT_REGION(bit >> 5u)) & (1u << (bit & 31u))) == 0u) return reported;
    vec3 local = vec3(block & 7) + fract(nearBlock);
    ivec3 cell = block >> 3;
    const float reach = 8.0;
    float level = 0.0;
    for (int z = -1; z <= 1; ++z) {
        for (int y = -1; y <= 1; ++y) {
            for (int x = -1; x <= 1; ++x) {
                ivec3 offset = ivec3(x, y, z);
                uint h = lodLightHash(cell + offset);
                uint value = uint(LOD_LIGHT_SAMPLE(lodLightSlot(h)));
                if (!lodLightMatches(value, h)) continue;
                uint xyz = value >> 17u;
                vec3 samplePos = vec3(uvec3(xyz, xyz >> 3u, xyz >> 6u) & 7u) + 0.5;
                vec3 delta = vec3(offset * 8) + samplePos - local;
                float travel = dot(abs(delta), vec3(1.0));
                if (travel >= reach || dot(normal, delta) < -0.75) continue;
                float estimate = (float(value >> 26u) - travel) * (1.0 - smoothstep(6.0, reach, travel));
                level = max(level, estimate);
            }
        }
    }
    return max(reported, decodeLightmapChannel(level * 16.0));
}
#endif
#endif
