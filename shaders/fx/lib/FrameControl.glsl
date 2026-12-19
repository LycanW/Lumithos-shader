#ifndef LIB_FRAME_CONTROL_GLSL
#define LIB_FRAME_CONTROL_GLSL
#include "/lib/Resources.glsl"

struct NubisGridOrigin {
    ivec2 cell;
    vec2 fraction;
};
const int nubisOriginCount = 14;
const int cloudUpdatePeriod = 64;
const int cloudFrames = cloudUpdatePeriod + 1;

struct NubisViewFrame {
    vec2 skyAngles; // Rendered sun and shadow-caster angles, in turns.
    int clockTransition;
    ivec4 cameraDay;
    vec4 fractionTime;
    ivec4 viewport; // Render width, height, frame index and last camera/clock cut.
};

// Shared Lumi-FX frame-control & terrain-grid SSBO (binding 8):
//   [0..63]       64 B  : RenderDispatch indirect commands (full8 @0, halfX8 @16, half8 @32, full16 @48)
//   [64..4495]  4432 B  : NubisDomain state & indirect command (nubisDomeDispatch @64)
//   [4496..]    dynamic : TerrainGrid ivec4 records[] (LOD block lights, valley fog, water caustics)
layout(std430, binding = 8) buffer LumiFrameBuffer {
    uvec4 full8, halfX8, half8, full16;
    uvec4 nubisDomeDispatch;
    NubisGridOrigin nubisOrigin[nubisOriginCount];
    ivec2 nubisWeatherCenter, nubisWeatherShift;
    vec2 nubisWeatherFraction;
    int nubisWeatherValid, nubisDomeRefresh;
    NubisViewFrame nubisFrames[cloudFrames];
    ivec4 terrainRecords[];
} lumiFrame;

#endif
