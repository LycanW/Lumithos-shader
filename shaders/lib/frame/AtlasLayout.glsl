#ifndef LUMI_ATLAS_LAYOUT_GLSL
#define LUMI_ATLAS_LAYOUT_GLSL

// Fixed addresses in the shared RGBA32F texture. Writers can bind an image
// and readers a sampler without importing each other's access qualifiers.
const ivec2 CAMERA_EXPOSURE_TEXEL = ivec2(0, 0);
const ivec2 LIGHT_HISTORY_TEXEL = ivec2(1, 0);
const ivec2 CAMERA_WHITE_BALANCE_TEXEL = ivec2(2, 0);
const int CAMERA_VIEWFINDER_HISTOGRAM_ROW = 1;
const int IRRADIANCE_CAMERA = 0;
const int IRRADIANCE_OPEN = 1;
const int IRRADIANCE_HAND = 2;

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

#endif
