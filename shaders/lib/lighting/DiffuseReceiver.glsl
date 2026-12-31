#ifndef LIB_DIFFUSE_RECEIVER_GLSL
#define LIB_DIFFUSE_RECEIVER_GLSL

#include "/lib/surface/ViewDirections.glsl"
#include "/lib/frame/Projection.glsl"
#include "/lib/surface/GBuffer.glsl"

#include "/lib/sampling/DiffuseSampling.glsl"
#include "/lib/trace/VoxelTraceHit.glsl"

bool loadDiffuseReceiver(ivec2 px, out vec3 viewPos, out vec3 worldPos,
                         out vec3 geoNormal, out vec3 shadeNormal) {
    float depth = texelFetch(depthtex1, px, 0).r;
    if (depth >= 0.999999) return false;
    float rough;
    bool isHand;
    readGBufferRoughHand(px, rough, isHand);
    if (isHand) return false;
    readGBufferNormals(px, geoNormal, shadeNormal);
    vec2 uv = (vec2(px) + 0.5) * texelSize();
    viewPos = screenToView(vec3(uv, depth));
    worldPos = viewToWorld(viewPos);
    return true;
}

vec3 diffuseRayOrigin(vec3 viewPos, vec3 worldPos, vec3 geoNormal) {
    vec3 eyeToSurf = mat3(gbufferModelViewInverse) * viewPos;
    float camDist;
    vec3 toCam = surfaceToEye(eyeToSurf, camDist);
    return makeCornerSafeRayOrigin(worldPos, geoNormal, toCam, camDist);
}

#endif
