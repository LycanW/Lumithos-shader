
#include "/program/IrisBindings.glsl"
#include "/lib/environment/Clouds.glsl"

layout(local_size_x = 8, local_size_y = 8) in;

#if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
uniform sampler2D scratchTex;
layout(rgba16f) uniform image2D colorimg0;
layout(rgba16f) uniform writeonly image2D colorimg5;
#include "/lib/environment/ScreenCloud.glsl"
#endif

void main() {
    #if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1 && DEBUG_VIEW == 0
    ivec2 px = ivec2(gl_GlobalInvocationID.xy);
    ivec2 res = ivec2(screenSize());
    if (any(greaterThanEqual(px, res))) return;

    ivec2 scratchPx = px + scratchRightOffset();
    if (any(greaterThanEqual(scratchPx, textureSize(scratchTex, 0))) ||
        cloudTiles.frameStamp != cloudFrameStamp()) return;
    uint route = uint(texelFetch(scratchTex, scratchPx, 0).r);
    if (route != cloudOverSky && route != cloudOverGeometry) return;
    vec3 ray = screenCloudRay(px);
    vec2 uv = cloudDomeDirToUV(ray, cloudDomeIncludesLowerHemisphere());
    compositeScreenCloud(px, cloudAtlasResolve(uv, ray, diffuseAtmosphere(ray)), route == cloudOverSky);
    #endif
}
