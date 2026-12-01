#version 460 compatibility
#include "/lib/Config.glsl"
#if defined(IRIS_FEATURE_RAY_QUERY_CHUNKS) && SPECULAR_BOUNCES == 1
#define CHUNK_TRACE_REUSE
#endif
#include "/program/WholeRaySplit.glsl"
