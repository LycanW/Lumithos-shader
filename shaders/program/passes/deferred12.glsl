#include "/program/IrisBindings.glsl"
#include "/lib/LightFilter.glsl"
#ifdef DENSE_LIGHT_INPUT
    #define FILTER_STEP 3
#else
    #define FILTER_STEP 6
    #define GLOSS_FILTER_STEP 2
#endif
#define FILTER_SOURCE 1
#define FILTER_RESOLVE
#include "/program/LightSpatial.glsl"
