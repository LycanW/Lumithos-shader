#ifndef LIB_DISTANT_DEPTH_GLSL
#define LIB_DISTANT_DEPTH_GLSL
#include "/lib/Resources.glsl"

#ifdef DISTANT_HORIZONS
uniform mat4 dhProjectionInverse;
uniform float dhFarPlane;
uniform sampler2D dhDepthTex0;
uniform sampler2D dhDepthTex1;

// The LOD depth attachment has its own near and far planes. Its live depth is
// opaque during deferred; the opaque-only copy is available during translucency.
bool distantViewAt(sampler2D depthMap, ivec2 px, out vec3 viewPos) {
    float depth = texelFetch(depthMap, px, 0).r;
    if (depth <= 0.0 || depth >= 1.0) return false;
    vec2 xy = (vec2(px) + 0.5) * (2.0 * texelSize()) - 1.0 - currentTaaJitterNdc();
    vec4 view = dhProjectionInverse * vec4(xy, depth * 2.0 - 1.0, 1.0);
    if (view.w <= 0.0) return false;
    viewPos = view.xyz / view.w;
    return viewPos.z < 0.0;
}

// A native near plane with an infinite far plane fits both sets of geometry
// in one increasing depth domain. Preserve 1.0 as the empty-sky sentinel.
float extendedDepth(float viewZ) {
    float depth = 1.0 - near / max(near, viewZ);
    return min(depth, uintBitsToFloat(0x3f7fffffu));
}
#endif

float sceneViewDepth(float depth) {
    #ifdef DISTANT_HORIZONS
        return near / max(1.0 - depth, 1e-8);
    #else
        return linearizeDepth(depth);
    #endif
}

bool sceneSkyDepth(float depth) {
    #ifdef DISTANT_HORIZONS
        return depth >= 1.0;
    #else
        return depth >= 0.999999;
    #endif
}

vec3 screenToSceneView(vec2 uv, float depth) {
    #ifdef DISTANT_HORIZONS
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
    #ifdef DISTANT_HORIZONS
        return distantViewAt(dhDepthTex0, px, viewPos);
    #else
        return false;
    #endif
}
#endif
