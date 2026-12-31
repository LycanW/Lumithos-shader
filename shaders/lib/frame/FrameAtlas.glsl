#ifndef LIB_FRAME_ATLAS_GLSL
#define LIB_FRAME_ATLAS_GLSL

#include "/lib/frame/AtlasLayout.glsl"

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
