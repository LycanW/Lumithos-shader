#include "/lib/core/Config.glsl"

#ifdef LUMI_SPATIAL_RESOLVE
    #include "/program/post/DepositRadiance.glsl"
#else
    #include "/program/post/Reactivity.glsl"
#endif
