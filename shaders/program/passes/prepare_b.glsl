// Scan one sprite per workgroup, including the one-texel border in each mip.
// A zero result always means full geometry. Recompute even for animated tiles.
#include "/program/IrisBindings.glsl"
#include "/lib/scene/VoxelOccupancy.glsl"
layout(local_size_x = 32) in;
const ivec3 workGroups = ivec3(2048, 1, 1);

shared uint leftEdge, rightEdge, topEdge, bottomEdge, pointLevels;
void main() {
#ifdef TRACK2_CUTOUT_BOUNDS
    uint slot = gl_WorkGroupID.x;
    uint key = spriteBounds[slot].x;
    if (key == 0u) return;
    int lane = int(gl_LocalInvocationIndex);
    if (lane == 0) {
        leftEdge = 16u; rightEdge = 16u; topEdge = 16u; bottomEdge = 16u;
        pointLevels = 0u;
    }
    barrier();
    if (lane < 28) {
        int lod = int(lane >= 18);
        int x = lane - 18 * lod - 1;
        int width = 16 >> lod;
        ivec2 base = ivec2(uvec2(key, key >> 10u) & 1023u) * width;
        int first = width + 1, last = -2;
        for (int y = -1; y <= width; ++y) {
            if (texelFetch(lumiBlockAtlas, base + ivec2(x, y), lod).a >= 0.099) {
                first = min(first, y);
                last = y;
            }
        }
        if (last >= first) {
            atomicMin(leftEdge, uint(max(0, x) << lod));
            atomicMin(rightEdge, uint(max(0, width - 1 - x) << lod));
            atomicMin(topEdge, uint(max(0, first) << lod));
            atomicMin(bottomEdge, uint(max(0, width - 1 - last) << lod));
            // A bilinear alpha can change by at most 1/8 across these two
            // samples. Only waive its half-texel support on a sharp step.
            if (first > 0) {
                vec2 edge = vec2(base + ivec2(x, first)) + vec2(0.5, 0.0);
                vec2 size = vec2(textureSize(lumiBlockAtlas, lod));
                float before = textureLod(lumiBlockAtlas, (edge - vec2(0.0, 0.0625)) / size, float(lod)).a;
                float after = textureLod(lumiBlockAtlas, (edge + vec2(0.0, 0.0625)) / size, float(lod)).a;
                if (after - before > 0.25) atomicOr(pointLevels, 1u << lod);
            }
        }
    }
    barrier();
    if (lane == 0 && leftEdge + rightEdge < 16u && topEdge + bottomEdge < 16u) {
        // Keep 1 base-level pixel for bilinear LOD 1, and 1/4 pixel for
        // UV quantization, ties and packing. Preorient once per sprite.
        vec4 margin = vec4(leftEdge, topEdge, rightEdge, bottomEdge);
        margin = max(margin - (pointLevels == 3u ? 0.25 : 1.25), 0.0) / 16.0;
        if ((key & (1u << 20u)) != 0u) margin.xz = margin.zx;
        if ((key & (1u << 21u)) != 0u) margin.yw = margin.wy;
        if ((key & (1u << 22u)) == 0u) margin = margin.yxwz;
        spriteBounds[slot].y = packUnorm4x8(margin);
    }
#endif
}
