#ifndef LUMI_IRIS_BINDINGS_GLSL
#define LUMI_IRIS_BINDINGS_GLSL

// This is the per-program resource signature. The stage selects its access
// qualifiers before this point. Modules own the layouts and all decoding.
#include "/lib/core/Config.glsl"
#include "/lib/core/Math.glsl"
#include "/lib/sampling/BlueNoise.glsl"
#include "/lib/surface/GBufferEncoding.glsl"
#include "/lib/upscale/FsrHistoryLayout.glsl"
#include "/lib/frame/FrameControl.glsl"
#include "/lib/frame/IrisInputs.glsl"
#include "/lib/scene/OccupancyImages.glsl"
#include "/lib/environment/AtmosphereStorage.glsl"
#include "/lib/scene/WorldStorage.glsl"
#include "/lib/frame/Viewport.glsl"
#include "/lib/scene/Grid.glsl"
#include "/lib/frame/Celestial.glsl"

#endif
