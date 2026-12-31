#ifndef LIB_DISTANT_DEPTH_GLSL
#define LIB_DISTANT_DEPTH_GLSL

#include "/lib/frame/Projection.glsl"

#if defined(DISTANT_HORIZONS) || defined(VOXY)
#define LOD_MOD_ACTIVE
#endif

#ifdef DISTANT_HORIZONS
uniform mat4 dhProjectionInverse;
uniform sampler2D dhDepthTex0;
uniform sampler2D dhDepthTex1;
#define LOD_DEPTH_OPAQUE dhDepthTex1
#define LOD_DEPTH_LIVE   dhDepthTex0
#define LOD_DEPTH_DEFERRED_OPAQUE dhDepthTex0
#elif defined(VOXY)
uniform mat4 vxProjInv;
uniform sampler2D vxDepthTexOpaque;
uniform sampler2D vxDepthTexTrans;
#define LOD_DEPTH_OPAQUE vxDepthTexOpaque
#define LOD_DEPTH_LIVE   vxDepthTexTrans
#define LOD_DEPTH_DEFERRED_OPAQUE vxDepthTexOpaque
#endif

// Coverage is a world-space radius. Projection far planes include clipping
// margins and are still needed separately for depth and screen-space tracing.
float terrainCoverage() {
    float radius = far;
    #ifdef DISTANT_HORIZONS
        radius = max(radius, float(dhRenderDistance));
    #endif
    #ifdef VOXY
        radius = max(radius, float(vxRenderDistance) * 16.0);
    #endif
    return radius;
}

float lodFarPlane() {
    float lodFar = far;
    #ifdef DISTANT_HORIZONS
        lodFar = max(lodFar, dhFarPlane);
    #endif
    #ifdef VOXY
        lodFar = max(lodFar, float(vxRenderDistance) * 16.0);
    #endif
    return lodFar;
}

#ifdef LOD_MOD_ACTIVE
// The LOD depth attachment has its own near and far planes.
// For DH, dhDepthTex0 is opaque during deferred and dhDepthTex1 is opaque during translucency.
// For Voxy, vxDepthTexOpaque is always opaque and vxDepthTexTrans includes Voxy translucents.
bool distantViewAt(sampler2D depthMap, ivec2 px, out vec3 viewPos) {
    #ifdef DISTANT_HORIZONS
        float depth = texelFetch(depthMap, px, 0).r;
        if (depth <= 0.0 || depth >= 1.0) return false;
        vec2 xy = (vec2(px) + 0.5) * (2.0 * texelSize()) - 1.0 - currentTaaJitterNdc();
        vec4 view = dhProjectionInverse * vec4(xy, depth * 2.0 - 1.0, 1.0);
        if (view.w <= 0.0) return false;
        viewPos = view.xyz / view.w;
        return viewPos.z < 0.0;
    #else
        ivec2 lodSize = textureSize(depthMap, 0);
        if (any(lessThan(px, ivec2(0))) || any(greaterThanEqual(px, lodSize))) return false;
        float depth = texelFetch(depthMap, px, 0).r;
        if (depth <= 0.0 || depth >= 1.0) return false;
        vec2 invLodSize = 1.0 / vec2(lodSize);
        vec2 xy = (vec2(px) + 0.5) * (2.0 * invLodSize) - 1.0 - currentTaaJitterPx() * (2.0 * invLodSize);
        vec4 view = vxProjInv * vec4(xy, depth * 2.0 - 1.0, 1.0);
        if (view.w <= 0.0) return false;
        viewPos = view.xyz / view.w;
        return viewPos.z < 0.0;
    #endif
}

// A native near plane with an infinite far plane fits both sets of geometry
// in one increasing depth domain. Preserve 1.0 as the empty-sky sentinel.
float extendedDepth(float viewZ) {
    float depth = 1.0 - near / max(near, viewZ);
    return min(depth, uintBitsToFloat(0x3f7fffffu));
}
#endif

float sceneViewDepth(float depth) {
    #ifdef LOD_MOD_ACTIVE
        return near / max(1.0 - depth, 1e-8);
    #else
        return linearizeDepth(depth);
    #endif
}

bool sceneSkyDepth(float depth) {
    #ifdef LOD_MOD_ACTIVE
        return depth >= 1.0;
    #else
        return depth >= 0.999999;
    #endif
}

vec3 screenToSceneView(vec2 uv, float depth) {
    #ifdef LOD_MOD_ACTIVE
        vec3 ray = screenToView(vec3(uv, 0.5));
        return ray * (sceneViewDepth(depth) / -ray.z);
    #else
        return screenToView(vec3(uv, depth));
    #endif
}

bool opaqueSceneView(ivec2 px, out vec3 viewPos) {
    float depth = texelFetch(depthtex1, px, 0).r;
    if (depth < 0.999999) {
        viewPos = screenToView(vec3((vec2(px) + 0.5) * texelSize(), depth));
        return true;
    }
    #ifdef LOD_MOD_ACTIVE
        return distantViewAt(LOD_DEPTH_DEFERRED_OPAQUE, px, viewPos);
    #else
        return false;
    #endif
}
#endif
