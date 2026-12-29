#ifndef LIB_DIFFUSE_SAMPLING_GLSL
#define LIB_DIFFUSE_SAMPLING_GLSL

#include "/lib/Resources.glsl"

// Matches the indirect dispatch dimensions in shaders.properties.
#if DEBUG_VIEW == 1 || DIFFUSE_TRACE_RES == 2
    #define DIFFUSE_MODE 2
#elif DIFFUSE_TRACE_RES == 1
    #define DIFFUSE_MODE 1
#else
    #define DIFFUSE_MODE 0
#endif

// A full diffuse dispatch visits every possible glossy receiver.
#if defined(SPECULAR_REFLECTIONS) && SPECULAR_LOBE_MODE == 0 && DIFFUSE_MODE == 2 && defined(DIFFUSE_PATH_TRACING)
    #define LUM_SHARED_CONNECTION
#endif

// Both tracing passes sample the same receiver and use the invocation as the noise pixel.
ivec2 diffusePixel(ivec2 tid) {
    #if DIFFUSE_MODE == 0
        int y = frameCounter & 1;
        return tid * 2 + ivec2(((frameCounter >> 1) ^ y) & 1, y);
    #elif DIFFUSE_MODE == 1
        return ivec2(tid.x * 2 + ((tid.y ^ frameCounter) & 1), tid.y);
    #else
        return tid;
    #endif
}

int diffuseNoiseIndex() {
    #if DIFFUSE_MODE == 0
        return (frameCounter >> 2) + (frameCounter & 3) * 197;
    #elif DIFFUSE_MODE == 1
        return (frameCounter >> 1) + (frameCounter & 1) * 197;
    #else
        return frameCounter;
    #endif
}

bool diffuseTraced(ivec2 p) {
    #if DIFFUSE_MODE == 0
        return all(equal(p & 1, diffusePixel(ivec2(0))));
    #elif DIFFUSE_MODE == 1
        return diffusePixel(ivec2(p.x >> 1, p.y)).x == p.x;
    #else
        return true;
    #endif
}

// Quarter-rate reconstruction adds the diagonal sample before temporal filtering.
bool diffuseField(ivec2 p) {
    #if DIFFUSE_MODE == 0
        ivec2 delta = p ^ diffusePixel(ivec2(0));
        return ((delta.x ^ delta.y) & 1) == 0;
    #else
        return diffuseTraced(p);
    #endif
}

#endif
