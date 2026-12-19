#include "/lib/LightFilter.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
layout(rgba16f) uniform writeonly image2D taaHistImg;
#ifdef SPECULAR_REFLECTIONS
layout(rgba16f) uniform writeonly image2D glossHistoryImg;
#endif

vec4 repairShortHistory(ivec2 p,FilterSurface s,FilterPlane plane,bool glossy) {
    vec4 slow=texelFetch(taaHistTex,slowPixel(p,glossy),0),fast=texelFetch(taaHistTex,lightPairPixel(p,glossy),0);
    if(s.z<=0.0 || (glossy && s.rough<0.0) || slow.a>4.0) return fast;
    int stride=int(round((glossy ? mix(2.0, 14.0, smoothstep(0.10, 0.50, s.rough)) : 14.0)/(1.0+max(slow.a,1.0))));
    vec3 total=slow.rgb;
    float sum=slow.a>0.0?1.0:0.0;
    for(int y=-2;y<=2;++y) for(int x=-2;x<=2;++x) {
        if(x==0 && y==0) continue;
        ivec2 offset=ivec2(x,y)*stride,q=p+offset;
        if(!inFrame(q)) continue;
        vec4 sampleValue=texelFetch(taaHistTex,slowPixel(q,glossy),0);
        if(sampleValue.a<=0.0) continue;
        FilterSurface n=filterSurface(q);
        float w=filterTapWeight(s,n,plane,offset,glossy);
        total+=w*sampleValue.rgb;sum+=w;
    }
    return vec4(sum>0.0?total/sum:fast.rgb,fast.a);
}

void main() {
    ivec2 p=ivec2(gl_GlobalInvocationID.xy);
    if(!inFrame(p)) return;
    FilterSurface s=filterSurface(p);
    FilterPlane plane=filterPlane(p,s.face);
    imageStore(taaHistImg,repairPixel(p,false),repairShortHistory(p,s,plane,false));
    #ifdef SPECULAR_REFLECTIONS
        imageStore(glossHistoryImg,repairPixel(p,true),repairShortHistory(p,s,plane,true));
    #endif
}
