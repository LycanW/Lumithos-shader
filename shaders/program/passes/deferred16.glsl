layout(rgba16f) uniform writeonly image2D scratchImg;
#define WRITE_WATER_FOG
#include "/lib/WaterFog.glsl"
#include "/lib/DistantDepth.glsl"

// One sample per 4x4 render pixels. The neighboring scratch tile holds the
// ray endpoint so the resolve can reject samples across a foreground edge.
layout(local_size_x = 4, local_size_y = 4) in;
void main() {
    #if defined(TERRAIN_FOG) && DEBUG_VIEW == 0
    ivec2 q = ivec2(gl_GlobalInvocationID.xy);
    ivec2 res = renderRes();
    if (any(greaterThanEqual(q, (res + 3) / 4))) return;
    #ifdef DISTANT_HORIZONS
        storeWaterFog(q, res);
    #endif
    ivec2 px = min(4 * q + 2, res - 1);
    vec3 view;
    bool surface = opaqueSceneView(px, view);
    if (!surface) view = screenToView(vec3((vec2(px) + 0.5) * texelSize(), 0.5));
    float end = surface ? min(length(view), fogRange) : fogRange;
    vec3 ray = normalize(mat3(gbufferModelViewInverse) * view);
    #ifdef TAA_ENABLED
        float jitter = stbn2D(q, frameCounter, 27u).x;
    #else
        float jitter = 0.5;
    #endif
    imageStore(scratchImg, q, traceTerrainFog(ray, end, jitter, 24));
    imageStore(scratchImg, q + ivec2(res.x, 0), vec4(end));
    #endif
}
