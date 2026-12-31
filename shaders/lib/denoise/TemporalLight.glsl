#ifndef LUMI_TEMPORAL_LIGHT_GLSL
#define LUMI_TEMPORAL_LIGHT_GLSL

#include "/lib/core/Color.glsl"
#include "/lib/history/GuideLayout.glsl"
#include "/lib/frame/Projection.glsl"
#include "/lib/core/Bilinear.glsl"
#include "/lib/denoise/LightFilter.glsl"
#include "/lib/history/SurfaceGuide.glsl"

struct Footprint { ivec2 origin; vec4 weights, glossWeights; };
struct History { vec4 slow, fast; vec2 distances; float support; };

vec2 projectPrevious(vec3 view,vec2 jitter) {
    vec4 clip=gbufferPreviousProjection*vec4(view,1.0);
    return clip.w>0.0 ? (0.5+0.5*(clip.xy/clip.w+jitter))*screenSize()-0.5 : vec2(-3.0);
}

Footprint previousFootprint(vec2 pos,vec3 receiver,FilterSurface s,vec2 jitter,float allowRelax) {
    Footprint b=Footprint(ivec2(floor(pos)),vec4(0.0),vec4(0.0));
    vec3 n=mat3(gbufferPreviousModelView)*s.face;
    vec2 f=fract(pos);
    for(int i=0;i<4;++i) {
        ivec2 k=bilinearCorner(i), q=b.origin+k;
        if(!inFrame(q)) continue;
        vec4 prev=texelFetch(prevGuideTex,q+prevGuideOffset(frameCounter-1),0);
        if(prev.w<=0.0 || dot(s.face,lumiUnpackNormal16(uint(prev.x)))<0.9) continue;
        #ifdef SPECULAR_REFLECTIONS
            if (historyHasGloss(prev) != (s.rough >= 0.0)) continue;
        #endif
        vec2 ndc=(vec2(q)+0.5)*(2.0*texelSize())-1.0-jitter;
        vec3 ray=vec3((ndc+gbufferPreviousProjection[2].xy)/vec2(gbufferPreviousProjection[0][0],gbufferPreviousProjection[1][1]),-1.0);
        float gap=abs(dot(prev.w*ray-receiver,n));
        if(gap>max(0.008,-receiver.z*(0.01+2.0*texelSize().y))) continue;
        float cosine=dot(s.normal,lumiUnpackNormal16(uint(prev.y)));
        if(cosine<0.0) continue;
        float tapWeight=bilinearTapWeight(f,k);
        b.weights[i]=tapWeight;
        #ifdef SPECULAR_REFLECTIONS
            float gw=glossWeight(s.rough,prev.z,cosine);
            // Relax subpixel LabPBR normal variation on same-point surface reprojection to prevent distant block-bevel blackouts;
            // keep virtualPixel strictly matched (allowRelax = 0.0) so it never smears dark rivets or cross-roughness gloss.
            float relaxGw=exp(-abs(s.rough-prev.z)/max(s.rough,0.12))*pow(max(cosine,0.0),8.0)*0.25*allowRelax;
            b.glossWeights[i]=tapWeight*max(gw,relaxGw);
        #endif
    }
    return b;
}

History lookup(sampler2D source,Footprint b,bool glossy) {
    History h=History(vec4(0),vec4(0),vec2(0),0.0);
    for(int i=0;i<4;++i) {
        float w=glossy?b.glossWeights[i]:b.weights[i];
        if(w<=0.0) continue;
        ivec2 q=b.origin+bilinearCorner(i);
        vec4 slow=texelFetch(source,q,0);
        if(slow.a<=0.0) continue;
        h.slow+=w*slow;
        h.fast+=w*texelFetch(source,workPixel(q,1),0);
        if(glossy) h.distances+=w*texelFetch(source,glossTrackingPixel(q, frameCounter - 1),0).xy;
        h.support+=w;
    }
    if(h.support>1e-5) {
        h.slow/=h.support; h.fast/=h.support; h.distances/=h.support;
    } else {
        h=History(vec4(0),vec4(0),vec2(0),0.0);
    }
    return h;
}

void updateMeans(History h, vec4 sampleValue, float age, float observation, float confidence, vec2 maxAges,
                 out vec4 slow, out vec4 fast) {
    if(sampleValue.a<0.0) {slow=h.slow;fast=h.fast;return;}
    // Never let checkerboard inference cadence suppress an explicit history-confidence rejection.
    vec2 weights=h.support>0.0 ? max(vec2(1.0-confidence),(1.0/min(vec2(age),maxAges))*observation) : vec2(1.0);
    // Softly damp extreme (>10x) single-ray Monte Carlo spikes in mature static slow history
    // while keeping fast mean untouched so genuine light toggles still snap cleanly through deferred7.
    vec3 slowSample = sampleValue.rgb;
    float y = luma(slowSample);
    if (h.support > 0.0 && age >= 12.0 && confidence > 0.65) {
        float histY = luma(h.slow.rgb);
        float maxSpike = max(histY * 10.0 + 0.6, 1.2);
        if (y > maxSpike) {
            float dampY = maxSpike + (y - maxSpike) / (1.0 + (y - maxSpike) / maxSpike);
            slowSample *= dampY / max(y, 1e-5);
        }
    }
    slow=vec4(mix(h.slow.rgb,slowSample,weights.x),age);
    fast=vec4(mix(h.fast.rgb,sampleValue.rgb,weights.y),mix(h.fast.a,y*y,weights.x));
}

#endif
