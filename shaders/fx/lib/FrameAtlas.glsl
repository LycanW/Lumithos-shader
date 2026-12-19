#ifndef LIB_FRAME_ATLAS_GLSL
#define LIB_FRAME_ATLAS_GLSL

// The camera owns the first three texels and row 1. Keep field coordinates
// fixed when one of the optional grids is disabled (see shaders.properties).
const ivec2 fogLayerOrigin = ivec2(0, 2);
const ivec2 waterHeightOrigin = ivec2(0, 66);
#ifdef WATER_CAUSTICS
const ivec2 frameAtlasSize = ivec2(64, 130);
#elif defined(TERRAIN_FOG)
const ivec2 frameAtlasSize = ivec2(64, 66);
#endif

// Six directions each for camera sky, open sky and hand irradiance.
ivec2 irradianceCoord(int face, int row) {
    return ivec2(3 + 6 * row + face, 0);
}

#ifdef WRITE_FRAME_ATLAS
layout(rgba32f) uniform writeonly image2D exposureImg;
#else
uniform sampler2D exposureTex;
vec4 frameIrradiance(int face, int row) {
    return texelFetch(exposureTex, irradianceCoord(face, row), 0);
}
#endif
#endif
