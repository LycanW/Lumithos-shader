#include "/program/IrisBindings.glsl"
#include "/lib/denoise/LightFilter.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
layout(rgba16f) uniform writeonly image2D diffuseWorkImg;
#ifdef SPECULAR_REFLECTIONS
layout(rgba16f) uniform writeonly image2D glossWorkImg;
#endif

#include "/lib/denoise/ReconstructLight.glsl"

void main() {
    ivec2 p=ivec2(gl_GlobalInvocationID.xy);
    if (!inFrame(p)) return;
    FilterSurface s=filterSurface(p);
    FilterPlane plane=filterPlane(p,s.face);
    vec3 viewPos = filterViewPosition(p);
    // Advance on a 32-bit turn. Retain the 4x4 offsets even after
    // millions of frames, when adding them to float time loses bits.
    uint turn = uint(frameCounter) * 0x9e3779b9u + (uint((p.x & 3) * 4 + (p.y & 3)) << 28u);
    float phase = float(turn >> 8u) * (6.2831853 / 16777216.0);
    vec2 axis = vec2(cos(phase), sin(phase));
    mat2 rotation = mat2(axis, vec2(-axis.y, axis.x));
    #ifdef DIFFUSE_PATH_TRACING
        #if DIFFUSE_MODE == 2
            #define DIFFUSE_INPUT colortex3
        #else
            #define DIFFUSE_INPUT diffuseWorkTex
        #endif
        imageStore(diffuseWorkImg,workPixel(p,2),prepareLight(p,s,plane,DIFFUSE_INPUT,false,viewPos,rotation));
        #undef DIFFUSE_INPUT
    #endif
    #ifdef SPECULAR_REFLECTIONS
        imageStore(glossWorkImg,workPixel(p,2),prepareLight(p,s,plane,colortex4,true,viewPos,rotation));
    #endif
}
