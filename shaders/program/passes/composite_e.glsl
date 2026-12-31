#include "/lib/core/Config.glsl"

#ifndef RCAS_ACTIVE
    #include "/program/post/DepositRadiance.glsl"
#else
    #include "/program/post/Sharpen.glsl"
#endif
