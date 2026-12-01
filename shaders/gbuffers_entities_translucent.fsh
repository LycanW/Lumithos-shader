#version 460 compatibility
#if defined(IRIS_FEATURE_RAY_QUERY_CHUNKS) && defined(IRIS_FEATURE_RAY_QUERY_ENTITIES)
#extension GL_EXT_ray_query : require
#extension GL_EXT_ray_tracing_position_fetch : require
#extension GL_EXT_buffer_reference : require
#extension GL_EXT_buffer_reference_uvec2 : require
#define TRACE_TERRAIN_CHUNKS
#define TRACE_CHUNK_DIRECT
#endif
#define FSH
#define TRANSLUCENT_ENTITY
#include "/program/GBufferTranslucent.glsl"
