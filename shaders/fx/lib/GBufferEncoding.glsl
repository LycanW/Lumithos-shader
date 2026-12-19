#ifndef FX_LIB_GBUFFER_ENCODING_GLSL
#define FX_LIB_GBUFFER_ENCODING_GLSL

// colortex1.g. Callers that only need flags can keep their single-word fetch.
const uint GBUFFER_ENTITY_BIT = 1u << 23u;
const uint GBUFFER_HAND_BIT   = 1u << 24u;

bool gBufferIsEntity(uint word) { return (word & GBUFFER_ENTITY_BIT) != 0u; }
bool gBufferIsHand(uint word)   { return (word & GBUFFER_HAND_BIT) != 0u; }
float gBufferRoughness(uint word) { return float(word & 255u) * (1.0 / 255.0); }

#endif
