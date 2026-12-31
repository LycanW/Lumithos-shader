#include "/program/IrisBindings.glsl"
#include "/lib/denoise/LightFilter.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
layout(rgba16f) uniform writeonly image2D diffuseWorkImg, diffuseHistoryImg;
#ifdef SPECULAR_REFLECTIONS
layout(rgba16f) uniform writeonly image2D glossWorkImg, glossHistoryImg;
#endif

#include "/lib/denoise/HistoryRepair.glsl"

void main() {
    ivec2 p=ivec2(gl_GlobalInvocationID.xy);
    #ifdef DIFFUSE_PATH_TRACING
        cacheNeighborhood(diffuseWorkTex,0);
    #endif
    #ifdef SPECULAR_REFLECTIONS
        cacheNeighborhood(glossWorkTex,filterSignals-1);
    #endif
    // Every lane contributes to the neighborhood, including the partial edge tile.
    barrier();
    if(!inFrame(p)) return;
    FilterSurface s=filterSurface(p);
    vec4 slow,fast,seed;
    #ifdef DIFFUSE_PATH_TRACING
        adjustHistory(p,s,diffuseWorkTex,false,slow,fast,seed);
        imageStore(diffuseHistoryImg,p,slow);imageStore(diffuseHistoryImg,workPixel(p,1),fast);
        imageStore(diffuseWorkImg,workPixel(p,3),seed);
    #endif
    #ifdef SPECULAR_REFLECTIONS
        adjustHistory(p,s,glossWorkTex,true,slow,fast,seed);
        imageStore(glossHistoryImg,p,slow);imageStore(glossHistoryImg,workPixel(p,1),fast);
        imageStore(glossWorkImg,workPixel(p,3),seed);
    #endif
}
