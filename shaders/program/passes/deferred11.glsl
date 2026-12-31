#include "/program/IrisBindings.glsl"
#include "/lib/denoise/LightFilter.glsl"
#ifdef DENSE_LIGHT_INPUT
    #define FILTER_SOURCE 3
    #define FILTER_STEP 7
#else
    #define FILTER_SOURCE 0
    #define FILTER_STEP 11
    #define GLOSS_FILTER_STEP 4
#endif
#define FILTER_DEST 1
#include "/lib/denoise/LightSpatial.glsl"
