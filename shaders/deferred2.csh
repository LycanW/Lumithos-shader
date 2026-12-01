#version 460 compatibility
#if defined(IRIS_FEATURE_RAY_QUERY_CHUNKS)
#extension GL_EXT_ray_query : require
#extension GL_EXT_ray_tracing_position_fetch : require
#extension GL_EXT_buffer_reference : require
#extension GL_EXT_buffer_reference_uvec2 : require
#define TRACE_TERRAIN_CHUNKS
#define TRACE_CHUNK_DIRECT
#elif defined(IRIS_FEATURE_RAY_QUERY)
#extension GL_EXT_ray_query : require
#define TRACE_TERRAIN_HARDWARE
#endif

#include "/lib/Config.glsl"
#if defined(IRIS_FEATURE_RAY_QUERY_CHUNKS) && SPECULAR_BOUNCES == 1
#define CHUNK_TRACE_RECORD
#endif
#include "/program/WholeRaySplit.glsl"
