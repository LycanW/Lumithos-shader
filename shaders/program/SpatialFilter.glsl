#include "/lib/denoise/LightFilter.glsl"
#include "/lib/history/HistoryValidity.glsl"

layout(local_size_x = 8, local_size_y = 8) in;

#ifndef GLOSS_FILTER_STEP
    #define GLOSS_FILTER_STEP FILTER_STEP
#endif

#ifdef FILTER_RESOLVE
layout(rgba32f) uniform writeonly image2D exposureImg;
layout(rgba16f) uniform writeonly image2D colorimg3, colorimg4;
#else
layout(rgba16f) uniform writeonly image2D diffuseWorkImg;
#ifdef SPECULAR_REFLECTIONS
layout(rgba16f) uniform writeonly image2D glossWorkImg;
#endif
#endif

#include "/lib/denoise/LightSpatial.glsl"

void main() {
    ivec2 p=ivec2(gl_GlobalInvocationID.xy);
    #if FILTER_STEP == 1
        // The preload includes a barrier. Edge lanes retire only after it.
        preloadFirstSpatialTile();
    #endif
    if (!inFrame(p)) return;
    filterSpatialPixel(p);
}
