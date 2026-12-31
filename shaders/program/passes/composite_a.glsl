#include "/lib/core/Config.glsl"

#ifdef LUMI_SPATIAL_RESOLVE
    #include "/program/post/ResolveDisplay.glsl"
#else
    #include "/program/post/ShadingPyramid.glsl"
#endif
