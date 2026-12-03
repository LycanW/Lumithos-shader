#version 430 compatibility

#include "/lib/Clouds.glsl"
#include "/lib/ScreenCloudTiles.glsl"
#include "/lib/RenderScale.glsl"

layout(local_size_x = CLOUD_TILE_SIZE, local_size_y = CLOUD_TILE_SIZE) in;
WORKGROUPS_RENDER_HALF

#if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
uniform sampler2D scratchTex;

// A half-resolution tile covers sixteen full-resolution pixels plus a one-pixel halo per side.
const int routeTileSize = CLOUD_TILE_SIZE * 2 + 2;
shared uint routes[routeTileSize * routeTileSize];
shared uint samplesNeeded[2];

bool requestedCloudSample() {
    ivec2 start = ivec2(gl_LocalInvocationID.xy) * 2;
    // Nonzero bilinear weights can reach this sample from [2p-1, 2p+2] on both axes.
    uint need = 0u;
    for (int y = 0; y < 4; ++y) {
        for (int x = 0; x < 4; ++x) {
            need |= routes[(start.y + y) * routeTileSize + start.x + x];
        }
    }
    return need != 0u;
}
#endif

void main() {
    #if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
    uint lane = gl_LocalInvocationIndex;
    ivec2 res = ivec2(screenSize());
    uint rowWidth = (uint(res.x) + uint(2 * CLOUD_TILE_SIZE - 1)) / uint(2 * CLOUD_TILE_SIZE);
    uint colHeight = (uint(res.y) + uint(2 * CLOUD_TILE_SIZE - 1)) / uint(2 * CLOUD_TILE_SIZE);
    if (gl_WorkGroupID.x >= rowWidth || gl_WorkGroupID.y >= colHeight) return;
    ivec2 tileOrigin = ivec2(gl_WorkGroupID.xy) * (CLOUD_TILE_SIZE * 2) - 1;
    for (int i = int(lane); i < routes.length(); i += CLOUD_TILE_SIZE * CLOUD_TILE_SIZE) {
        ivec2 offset = ivec2(i % routeTileSize, i / routeTileSize);
        ivec2 pixel = clamp(tileOrigin + offset, ivec2(0), res - 1);
        routes[i] = uint(texelFetch(scratchTex, pixel + ivec2(res.x, 0), 0).r);
    }
    if (lane < 2u) samplesNeeded[lane] = 0u;
    barrier();

    ivec2 samplePixel = ivec2(gl_GlobalInvocationID.xy);
    if (all(lessThan(samplePixel, (res + 1) / 2)) && requestedCloudSample()) {
        atomicOr(samplesNeeded[lane / 32u], 1u << (lane % 32u));
    }
    barrier();
    if (lane != 0u || (samplesNeeded[0] | samplesNeeded[1]) == 0u) return;

    uint index = atomicAdd(cloudTiles.count, 1u);
    uint tile = gl_WorkGroupID.x + gl_WorkGroupID.y * rowWidth;
    cloudTiles.data[3u * index] = tile;
    cloudTiles.data[3u * index + 1u] = samplesNeeded[0];
    cloudTiles.data[3u * index + 2u] = samplesNeeded[1];
    atomicMax(cloudTiles.groupsX, min(index + 1u, cloudDispatchColumns));
    atomicMax(cloudTiles.groupsY, index / cloudDispatchColumns + 1u);
    #endif
}
