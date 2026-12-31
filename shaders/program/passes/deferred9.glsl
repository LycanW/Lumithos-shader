#include "/program/IrisBindings.glsl"
#include "/lib/denoise/LightFilter.glsl"
#ifdef DENSE_LIGHT_INPUT
    // One 8-direction ring, with an independent projected radius per lobe.
    // Keep variance 1/2 sum(step^2) after the shared 7 and 3 pixel passes.
    #define RADIAL_SUPPORT
    #define FILTER_STEP 53
    #define GLOSS_FILTER_STEP 19
    #define FILTER_DEST 3
#else
    #define FILTER_STEP 38
    #define GLOSS_FILTER_STEP 16
    #define FILTER_DEST 1
#endif
#define FILTER_SOURCE 0
#include "/lib/denoise/LightSpatial.glsl"
