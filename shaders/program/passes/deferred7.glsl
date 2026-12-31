#include "/program/IrisBindings.glsl"
#include "/lib/denoise/LightFilter.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
layout(rgba16f) uniform writeonly image2D diffuseWorkImg, diffuseHistoryImg;
#ifdef SPECULAR_REFLECTIONS
layout(rgba16f) uniform writeonly image2D glossWorkImg, glossHistoryImg;
#endif

#if defined(DIFFUSE_PATH_TRACING) && defined(SPECULAR_REFLECTIONS)
const int filterSignals=2;
#else
const int filterSignals=1;
#endif
// Each horizontal five-tap span belongs to as many as five receivers.
// The 8 x 8 outputs need 8 x (8 + 4) spans including the vertical halo.
// Keep unnormalized sums and the valid count so missing samples have no weight.
struct RowMoments {
    vec4 colorCount; // Responsive YCoCg and number of valid observations
    vec4 square;     // Second moments of responsive YCoCg and raw luma
    vec3 raw;        // Raw RGB sum
};
shared RowMoments rows[filterSignals][96];

// Neighboring 5x5 windows share the inner four samples of each row.
// Form both moments and preserve invalid taps without subtracting two large sums.
void appendObservation(inout RowMoments span, sampler2D work, ivec2 q) {
    vec4 raw = texelFetch(work, workPixel(q, 2), 0);
    if (raw.a < 0.0) return;
    vec3 value = rgbToYCoCg(texelFetch(work, workPixel(q, 1), 0).rgb);
    vec4 moment = vec4(value, luma(raw.rgb));
    span.colorCount += vec4(value, 1.0);
    span.square += moment * moment;
    span.raw += raw.rgb;
}

void cacheNeighborhood(sampler2D work, int signalIndex) {
    // The first 48 lanes cover four horizontal pairs in each of 12 rows.
    int pairIndex = int(gl_LocalInvocationIndex);
    if (pairIndex >= 48) return;
    int row = pairIndex * 2;
    ivec2 origin = ivec2(gl_WorkGroupID.xy) * 8 + ivec2(row % 8, row / 8) - 2;
    ivec2 last = ivec2(screenSize()) - 1;
    RowMoments sharedPart = RowMoments(vec4(0), vec4(0), vec3(0));
    for (int i = 1; i <= 4; ++i)
        appendObservation(sharedPart, work, clamp(origin + ivec2(i, 0), ivec2(0), last));
    RowMoments leftSpan = sharedPart;
    appendObservation(leftSpan, work, clamp(origin, ivec2(0), last));
    appendObservation(sharedPart, work, clamp(origin + ivec2(5, 0), ivec2(0), last));
    rows[signalIndex][row] = leftSpan;
    rows[signalIndex][row + 1] = sharedPart;
}

void adjustHistory(ivec2 p,FilterSurface s,sampler2D work,bool glossy,out vec4 slow,out vec4 fast,out vec4 seed) {
    slow=texelFetch(work,p,0); fast=texelFetch(work,workPixel(p,1),0);
    seed=vec4(0,0,0,-1);
    if(s.z<=0.0 || (glossy && s.rough<0.0)) return;
    if(slow.a<=0.0) return;
    // Short histories have no reliable temporal band yet. The first spatial
    // pass measures their variance and reconstructs display color together.
    if(youngHistory(slow.a)) {
        seed=vec4(slow.rgb,signalVariance(luma(slow.rgb),fast.a));
        return;
    }
    vec4 colorCount=vec4(0),square=vec4(0);
    vec3 rawMean=vec3(0);
    for(int y=0;y<5;++y) {
        RowMoments row=rows[glossy?filterSignals-1:0][int(gl_LocalInvocationIndex)+y*8];
        colorCount+=row.colorCount;
        square+=row.square;
        rawMean+=row.raw;
    }
    vec3 mean=colorCount.xyz, m2=square.xyz;
    float rawM2=square.w,n=colorCount.w;
    if(n<=0.0) return;
    mean/=n;rawMean/=n;
    vec3 sigma=sqrt(max(vec3(0),m2/n-mean*mean));
    vec3 old=slow.rgb, responsive=fast.rgb;
    vec3 oldYCC=rgbToYCoCg(old), fastYCC=rgbToYCoCg(responsive);
    vec4 center=texelFetch(work,workPixel(p,2),0);
    float noiseSigma=sqrt(signalVariance(luma(rawMean),rawM2/n));
    float motionGate=0.0;
    #ifdef SPECULAR_REFLECTIONS
        if(glossy) motionGate=texelFetch(glossHistoryTex,glossTrackingPixel(p, frameCounter),0).w;
    #endif
    // Small reflective patches (low valid count n in 5x5) have correlated pre-filtered raw samples;
    // prevent a single 1-SPP firefly from appearing as zero-variance consensus when static, while
    // restoring full responsive clamping during camera motion so moving reflections never smear.
    float patchRel=smoothstep(4.0,14.0,n);
    float staticNoise=noiseSigma*(1.0-motionGate);
    float effNoise=max(staticNoise,(1.0-patchRel)*max(luma(rawMean),luma(old))*(1.0-motionGate));
    // Widen responsive clamp band by local single-frame noise when static so clean slow history is not pulled
    // onto noisy 7-frame fast history during dark low-light Monte Carlo droughts.
    vec3 clampedSigma=sigma+vec3(1.5*effNoise,0.75*effNoise,0.75*effNoise);
    vec3 bounded=clampResponsive(oldYCC,fastYCC,mean,clampedSigma);
    float clipFactor=abs(fastYCC.x-oldYCC.x)>1e-6 ? clamp((bounded.x-oldYCC.x)/(fastYCC.x-oldYCC.x),0.0,1.0) : 0.0;
    slow.rgb=yCoCgToRgb(bounded);
    // Displace both estimates toward the neighborhood's current energy; gate acceleration by SNR when static,
    // and release it during camera motion so sliding reflections track responsively without ghosting.
    vec3 residual=rawMean-responsive;
    float remaining=luma(abs(residual));
    float deltaFastOld=luma(abs(responsive-old));
    float snrGate=mix(smoothstep(0.75*noiseSigma,2.5*noiseSigma+1e-4,deltaFastOld),1.0,motionGate);
    float acceleration=(glossy?0.99:2.0)*deltaFastOld*clipFactor*snrGate*mix(patchRel,1.0,motionGate);
    vec3 change=residual*min(1.0,acceleration/max(remaining,1e-6));
    slow.rgb+=change;fast.rgb+=change;
    float reset=center.a>=0.0?resetFraction(luma(old),luma(rawMean),sigma.x,max(staticNoise,0.25*noiseSigma))*mix(patchRel,1.0,motionGate):0.0;
    slow.rgb=max(mix(slow.rgb,center.rgb,reset),vec3(0));
    fast.rgb=max(mix(fast.rgb,center.rgb,reset),vec3(0));
    float variance=signalVariance(luma(old),fast.a);
    fast.a=variance+pow(luma(slow.rgb),2.0);
    seed=vec4(slow.rgb,variance);
}

void main() {
    ivec2 p=ivec2(gl_GlobalInvocationID.xy);
    #ifdef DIFFUSE_PATH_TRACING
        cacheNeighborhood(diffuseWorkTex,0);
    #endif
    #ifdef SPECULAR_REFLECTIONS
        cacheNeighborhood(glossWorkTex,filterSignals-1);
    #endif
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
