#include "/lib/frame/AtlasLayout.glsl"
#include "/lib/denoise/LightFilter.glsl"

float spatialTentWeight(int x, int y) {
    return float((2-abs(x))*(2-abs(y)));
}
layout(local_size_x = 8, local_size_y = 8) in;

#ifndef GLOSS_FILTER_STEP
    #define GLOSS_FILTER_STEP FILTER_STEP
#endif

#ifdef FILTER_RESOLVE
layout(rgba32f) uniform writeonly image2D exposureImg;
layout(rgba16f) uniform writeonly image2D colorimg3, colorimg4;
#else
layout(rgba16f) uniform writeonly image2D diffuseWorkImg;
#ifdef SPECULAR_REFLECTIONS
layout(rgba16f) uniform writeonly image2D glossWorkImg;
#endif
#endif

#if FILTER_STEP == 1
// An 8x8 spatial workgroup needs a two-pixel halo for all step-one taps.
shared vec4 tileGuide[144];
#ifdef DIFFUSE_PATH_TRACING
    shared vec4 tileDiffuse[144];
#endif
#ifdef SPECULAR_REFLECTIONS
shared vec4 tileGloss[144];
#endif

void preloadFirstSpatialTile() {
    ivec2 origin = ivec2(gl_WorkGroupID.xy) * 8 - 2;
    ivec2 lastPixel = ivec2(screenSize()) - 1;
    for (int i=int(gl_LocalInvocationIndex); i<144; i+=64) {
        ivec2 q=clamp(origin+ivec2(i%12,i/12),ivec2(0),lastPixel);
        ivec2 qWork=workPixel(q,FILTER_SOURCE);
        tileGuide[i]=texelFetch(lightGuideTex,q,0);
        #ifdef DIFFUSE_PATH_TRACING
            tileDiffuse[i]=texelFetch(diffuseWorkTex,qWork,0);
        #endif
        #ifdef SPECULAR_REFLECTIONS
            tileGloss[i]=texelFetch(glossWorkTex,qWork,0);
        #endif
    }
    barrier();
}

int spatialTileIndex(ivec2 p) {
    ivec2 q=p-ivec2(gl_WorkGroupID.xy)*8+2;
    return q.y*12+q.x;
}

FilterSurface firstSpatialSurface(ivec2 p) {
    return decodeFilterSurface(tileGuide[spatialTileIndex(p)]);
}

vec4 firstSpatialSignal(ivec2 p, bool glossy) {
    int i=spatialTileIndex(p);
    #if defined(DIFFUSE_PATH_TRACING) && defined(SPECULAR_REFLECTIONS)
        return glossy ? tileGloss[i] : tileDiffuse[i];
    #elif defined(SPECULAR_REFLECTIONS)
        return tileGloss[i];
    #elif defined(DIFFUSE_PATH_TRACING)
        return tileDiffuse[i];
    #else
        return vec4(0.0);
    #endif
}

vec4 firstVariance(ivec2 p, FilterSurface s, FilterPlane plane, bool glossy, float age, vec4 center, out float localVariance) {
    localVariance=max(center.a,0.0);
    if (youngHistory(age)) {
        vec3 sum = vec3(0.0);
        float total = 0.0, second = 0.0;
        for (int y=-2;y<=2;++y) for (int x=-2;x<=2;++x) {
            ivec2 delta=ivec2(x,y),q=p+delta;
            if (!inFrame(q)) continue;
            vec4 v=firstSpatialSignal(q,glossy);
            if(v.a<0.0) continue;
            FilterSurface n=firstSpatialSurface(q);
            // Bootstrap the same lobe that will be filtered and reprojected.
            float w=filterTapWeight(s,n,plane,delta,glossy);
            sum+=w*v.rgb;second+=w*(v.a+pow(luma(v.rgb),2.0));total+=w;
        }
        if(total<=1e-5) return center;
        vec3 mean=sum/total;
        // Fade the bootstrap footprint over the last two observations.
        // Interpolate second moments including the shift of their means.
        float broad=signalVariance(luma(mean),second/total)*max(1.0,4.0/(age+1.0));
        float a=center.a>=0.0 ? smoothstep(2.0,5.0,age) : 0.0;
        float shift=luma(center.rgb-mean);
        return vec4(mix(mean,center.rgb,a),mix(broad,localVariance,a)+a*(1.0-a)*shift*shift);
    }
    float sumVar=0.0, weightVar=0.0;
    float nbrMax1=0.0, nbrMax2=0.0, nbrValid=0.0;
    float centerFace=tileGuide[spatialTileIndex(p)].x;
    float dzMax=max(0.05, s.z*0.05);
    for (int y=-1;y<=1;++y) for (int x=-1;x<=1;++x) {
        ivec2 q=clamp(p+ivec2(x,y),ivec2(0),ivec2(screenSize())-1);
        vec4 tap=firstSpatialSignal(q,glossy);
        if(tap.a<0.0) continue;
        float w=spatialTentWeight(x,y);
        sumVar+=w*tap.a;weightVar+=w;
        if (x!=0 || y!=0) {
            vec4 gq=tileGuide[spatialTileIndex(q)];
            if (gq.w>0.0 && gq.x==centerFace && abs(gq.w-s.z)<dzMax && (!glossy || gq.z>=0.0)) {
                float ty=luma(tap.rgb);
                if (ty > nbrMax1) { nbrMax2 = nbrMax1; nbrMax1 = ty; }
                else if (ty > nbrMax2) { nbrMax2 = ty; }
                nbrValid+=1.0;
            }
        }
    }
    localVariance=sumVar/max(weightVar,1e-5);
    // Suppress isolated 1-2px fireflies on temporally accumulated history before A-Trous edge-stopping locks them in.
    if (nbrValid >= 2.0) {
        float cY = luma(center.rgb);
        float refY = (nbrValid >= 4.0) ? nbrMax2 : nbrMax1;
        float ceilY = max(refY * 1.5 + 0.01, 0.02);
        if (cY > ceilY) {
            center.rgb *= ceilY / max(cY, 1e-5);
        }
    }

    return center;
}
#endif

bool readWaveletNeighbor(ivec2 p, FilterSurface center, out FilterSurface neighbor) {
    #if FILTER_STEP == 1
        neighbor=firstSpatialSurface(p);
        return true;
    #else
        neighbor=filterSurface(p);
        return sameFilterPlane(neighbor.z,center.face,neighbor.face);
    #endif
}

float waveletWeight(FilterSurface a, FilterSurface b, FilterPlane plane, ivec2 delta) {
    #if FILTER_STEP == 1
        return surfaceWeight(a,b,plane,delta);
    #else
        return weightOnFilterPlane(a,b,plane,delta);
    #endif
}

struct WaveletSum { vec4 weighted; float weight, centerY, sensitivity; };
WaveletSum startSum(vec4 center,float variance,float sensitivity) {
    float w=center.a>=0.0?4.0:0.0;
    return WaveletSum(vec4(w*center.rgb,w*w*max(center.a,0.0)),w,luma(center.rgb),
                      center.a>=0.0?sensitivity/max(1e-4,sqrt(variance)):0.0);
}
void addTap(inout WaveletSum result,vec4 tap,float weight) {
    if(tap.a<0.0) return;
    float w=weight*exp(-result.sensitivity*abs(luma(tap.rgb)-result.centerY));
    result.weight+=w;
    result.weighted+=vec4(w*tap.rgb,w*w*tap.a);
}
#ifdef SPECULAR_REFLECTIONS
void addGlossTap(inout WaveletSum result,ivec2 tap,FilterSurface s,FilterSurface neighbor,float weight,float confidence) {
    float roughRelax=smoothstep(0.25,0.55,s.rough);
    float cosine=mix(dot(s.normal,neighbor.normal),1.0,max(0.3*(1.0-confidence),0.65*roughRelax));
    float gw=glossWeight(s.rough,neighbor.rough,cosine);
    // Broad rough lobes share nearly identical incident radiance across mild per-texel roughness variation.
    float roughW=mix(gw,max(gw,exp(-abs(s.rough-neighbor.rough)/max(s.rough,0.20))),roughRelax);
    #if FILTER_STEP == 1
        vec4 signal=firstSpatialSignal(tap,true);
    #else
        vec4 signal=texelFetch(glossWorkTex,workPixel(tap,FILTER_SOURCE),0);
    #endif
    addTap(result,signal,weight*roughW);
}
#endif
vec4 resolveSum(WaveletSum result,vec4 fallback) {
    float w=result.weight;
    return w>1e-4 ? result.weighted/vec4(vec3(w),w*w) : fallback;
}
#if FILTER_STEP >= 20 && defined(SPECULAR_REFLECTIONS) && defined(DIFFUSE_PATH_TRACING)
    #define ADAPT_WIDE_FILTER
    // Screen-space history is a reliability hint. It is not an additional
    // measurement. Invalid and newly exposed pixels keep the whole kernel.
    float wideSupport(vec4 value, float age, float motion) {
        if (value.a < 0.0) return 1.0;
        float lowAge = mix(8.0, 12.0, motion);
        float y = max(luma(value.rgb), 0.001);
        float energy = y * y * max(age, 1.0);
        float noisy = smoothstep(0.01, 0.04, value.a / energy);
        return max(noisy, 1.0 - smoothstep(4.0, lowAge, age));
    }
#endif

void main() {
    ivec2 p=ivec2(gl_GlobalInvocationID.xy);
    #if FILTER_STEP == 1
        preloadFirstSpatialTile();
    #endif
    if (!inFrame(p)) return;
    #if FILTER_STEP == 1
        FilterSurface s=firstSpatialSurface(p);
    #else
        FilterSurface s=filterSurface(p);
    #endif
    FilterPlane plane=filterPlane(p,s.face);
    ivec2 src=workPixel(p,FILTER_SOURCE);
    #ifdef DIFFUSE_PATH_TRACING
        vec4 diffuse=texelFetch(diffuseWorkTex,src,0);
        float dv=max(diffuse.a,0.0);
        bool filterDiffuse=s.z>0.0;
    #else
        const bool filterDiffuse=false;
    #endif
    #ifdef SPECULAR_REFLECTIONS
        vec4 gloss=texelFetch(glossWorkTex,src,0);
        float sv=max(gloss.a,0.0);
    #endif
    #ifdef SPECULAR_REFLECTIONS
        bool filterGloss=s.z>0.0 && s.rough>=0.0;
    #endif
    #if FILTER_STEP == 1
        #ifdef DIFFUSE_PATH_TRACING
            if (filterDiffuse) {
                float age=texelFetch(diffuseHistoryTex,p,0).a;
                diffuse=firstVariance(p,s,plane,false,age,diffuse,dv);
                filterDiffuse=!youngHistory(age);
            }
        #endif
        #ifdef SPECULAR_REFLECTIONS
            if(filterGloss) {
                float age=texelFetch(glossHistoryTex,p,0).a;
                gloss=firstVariance(p,s,plane,true,age,gloss,sv);
                filterGloss=!youngHistory(age);
            }
        #endif
    #endif
    #ifdef ADAPT_WIDE_FILTER
        vec4 tracking=texelFetch(glossHistoryTex,glossTrackingPixel(p, frameCounter),0);
        float diffuseSupport=wideSupport(diffuse,texelFetch(diffuseHistoryTex,p,0).a,tracking.w);
        float glossSupport=0.0;
        if(filterGloss) {
            glossSupport=max(1.0-smoothstep(0.45,0.70,tracking.z),
                             wideSupport(gloss,texelFetch(glossHistoryTex,p,0).a,tracking.w));
        }
        filterDiffuse=filterDiffuse && diffuseSupport>0.0;
        filterGloss=filterGloss && glossSupport>0.0;
    #endif
    bool filterNeighbors=filterDiffuse;
    #ifdef SPECULAR_REFLECTIONS
        filterNeighbors=filterNeighbors || filterGloss;
    #endif
    if(filterNeighbors) {
        #ifdef DIFFUSE_PATH_TRACING
            WaveletSum d=startSum(diffuse,dv,0.5);
        #endif
        #ifdef SPECULAR_REFLECTIONS
            #ifdef ADAPT_WIDE_FILTER
                float confidence=tracking.z;
            #else
                float confidence=texelFetch(glossHistoryTex,glossTrackingPixel(p, frameCounter),0).z;
            #endif
            // Smooth glossy surfaces keep strict edge-stopping; rough surfaces match diffuse's smoother sensitivity,
            // and low-confidence moving pixels relax edge-stopping to reconstruct rough blur cleanly.
            float roughSpecSens=mix(1.0,0.45,smoothstep(0.15,0.50,s.rough));
            WaveletSum g=startSum(gloss,sv,max(confidence*roughSpecSens,0.12*roughSpecSens));
            #if FILTER_STEP != GLOSS_FILTER_STEP
                int glossStep=int(round(mix(float(GLOSS_FILTER_STEP),float(FILTER_STEP),smoothstep(0.25,0.55,s.rough))));
                bool sameStep=glossStep==FILTER_STEP;
            #endif
        #endif
        for(int y=-1;y<=1;++y) for(int x=-1;x<=1;++x) {
            if(x==0 && y==0) continue;
            ivec2 offset=ivec2(x,y);
            #ifdef RADIAL_SUPPORT
                // Equal angle and radius. A diagonal tap is r/sqrt(2) on
                // each axis. Before rejection var(x) = var(y) = 3 r²/8.
                bool diagonal = (x != 0 && y != 0);
                const float kernel = 1.5;
                int radius = diagonal ? 37 : FILTER_STEP;
            #else
                float kernel = spatialTentWeight(x,y);
                const int radius = FILTER_STEP;
            #endif
            ivec2 delta=offset*radius,q=p+delta;
            FilterSurface neighbor;
            if(
                #ifdef ADAPT_WIDE_FILTER
                    (filterDiffuse || sameStep) &&
                #endif
                inFrame(q) && readWaveletNeighbor(q,s,neighbor)) {
                float w=kernel*waveletWeight(s,neighbor,plane,delta);
                #ifdef DIFFUSE_PATH_TRACING
                    #if FILTER_STEP == 1
                        if(filterDiffuse) addTap(d,firstSpatialSignal(q,false),w);
                    #else
                        if(filterDiffuse) addTap(d,texelFetch(diffuseWorkTex,src+delta,0),w);
                    #endif
                #endif
                #ifdef SPECULAR_REFLECTIONS
                    #if FILTER_STEP == GLOSS_FILTER_STEP
                        if(filterGloss) addGlossTap(g,q,s,neighbor,w,confidence);
                    #else
                        if(filterGloss && sameStep) addGlossTap(g,q,s,neighbor,w,confidence);
                    #endif
                #endif
            }
            #if defined(SPECULAR_REFLECTIONS) && FILTER_STEP != GLOSS_FILTER_STEP
                // Smooth glossy surfaces keep compact A-Trous steps; rough reflections expand smoothly to diffuse scale.
                int specRadius = glossStep;
                #ifdef RADIAL_SUPPORT
                    if (diagonal) specRadius = int(round(float(glossStep) * 0.70710678));
                #endif
                ivec2 glossDelta=offset*specRadius,glossPixel=p+glossDelta;
                if(filterGloss && !sameStep && inFrame(glossPixel) && readWaveletNeighbor(glossPixel,s,neighbor)) {
                    float w=kernel*waveletWeight(s,neighbor,plane,glossDelta);
                    addGlossTap(g,glossPixel,s,neighbor,w,confidence);
                }
            #endif
        }
        #ifdef DIFFUSE_PATH_TRACING
            #ifdef ADAPT_WIDE_FILTER
                if(filterDiffuse) diffuse=mix(diffuse,resolveSum(d,diffuse),diffuseSupport);
            #else
                if(filterDiffuse) diffuse=resolveSum(d,diffuse);
            #endif
        #endif
        #ifdef SPECULAR_REFLECTIONS
            #ifdef ADAPT_WIDE_FILTER
                if(filterGloss) gloss=mix(gloss,resolveSum(g,gloss),glossSupport);
            #else
                if(filterGloss) gloss=resolveSum(g,gloss);
            #endif
        #endif
    }
    #ifdef FILTER_RESOLVE
        #ifdef DIFFUSE_PATH_TRACING
            imageStore(colorimg3, p, vec4(diffuse.rgb,1.0));
        #endif
        #ifdef SPECULAR_REFLECTIONS
            // Mirrors bypass filtering. TAA consumes the original optical distance.
            vec4 raw = texelFetch(colortex4,p,0);
            float distance = raw.a < 0.0 ? 0.0 : (raw.a == 0.0 || raw.a >= 65504.0 ? 128.0 : raw.a);
            imageStore(colorimg4,p,vec4(s.rough < 0.0 ? raw.rgb : gloss.rgb,s.rough < 0.0 ? distance : 0.0));
        #endif
        if (all(equal(p,ivec2(0))))
            imageStore(exposureImg,LIGHT_HISTORY_TEXEL,vec4(float(frameCounter+1), screenSize(),0.0));
    #else
        #ifdef DIFFUSE_PATH_TRACING
            imageStore(diffuseWorkImg,workPixel(p,FILTER_DEST),diffuse);
        #endif
        #ifdef SPECULAR_REFLECTIONS
            imageStore(glossWorkImg,workPixel(p,FILTER_DEST),gloss);
        #endif
    #endif
}
