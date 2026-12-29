#ifndef LIB_FRAME_ATLAS_GLSL
#define LIB_FRAME_ATLAS_GLSL

// The camera owns the first three texels and row 1. Keep field coordinates
// fixed when one of the optional grids is disabled (see shaders.properties).
const ivec2 fogLayerOrigin = ivec2(0, 2);
const ivec2 waterHeightOrigin = ivec2(0, 66);
const int WATER_NOISE_CELLS = 128;
const ivec2 waveLatticeOrigin = ivec2(64, 0);
const ivec2 frameAtlasSize = ivec2(64 + WATER_NOISE_CELLS, 130);

// Six directions each for camera sky, open sky and hand irradiance.
ivec2 irradianceCoord(int face, int row) {
    return ivec2(3 + 6 * row + face, 0);
}

// The two rows beyond the wave lattice hold 32 groups x 6 RGB axes.
#define CAMERA_BATCH 128u
ivec2 cameraPartialCoord(uint group, uint axis) {
    int i = int(axis * 32u + group);
    return waveLatticeOrigin + ivec2(i % WATER_NOISE_CELLS, WATER_NOISE_CELLS + i / WATER_NOISE_CELLS);
}

#if defined(UPDATE_WATER_HEIGHT) || defined(RESOLVE_CAMERA_LIGHT)
// Read and write disjoint locations within the atlas.
layout(rgba32f) uniform image2D exposureImg;
#elif defined(WRITE_FRAME_ATLAS)
layout(rgba32f) uniform writeonly image2D exposureImg;
#else
uniform sampler2D exposureTex;
vec4 frameIrradiance(int face, int row) {
    return texelFetch(exposureTex, irradianceCoord(face, row), 0);
}
#endif
#endif
