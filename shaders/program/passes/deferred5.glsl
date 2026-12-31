#include "/lib/frame/AtlasLayout.glsl"
#include "/program/IrisBindings.glsl"
#include "/lib/history/GuideLayout.glsl"
#include "/lib/frame/Projection.glsl"
#include "/lib/core/Bilinear.glsl"
#include "/lib/denoise/LightFilter.glsl"
#include "/lib/history/SurfaceGuide.glsl"
#include "/lib/lighting/EmitterUpdates.glsl"
#ifdef ENTITY_REFLECTION_HISTORY
    #include "/lib/sampling/GlossLobe.glsl"
#endif
#if DIFFUSE_HISTORY_MODE == 2
uniform float diffuseHistoryFrameTime;
#endif

layout(local_size_x = 8, local_size_y = 8) in;
uniform sampler2D prevGuideTex, exposureTex;
layout(rgba16f) uniform writeonly image2D diffuseWorkImg;
#ifdef SPECULAR_REFLECTIONS
layout(rgba16f) uniform writeonly image2D glossWorkImg, glossHistoryImg;
#endif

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
        if(glossy) h.distances+=w*texelFetch(source,workPixel(q,3-(frameCounter&1)),0).xy;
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

void main() {
    ivec2 p=ivec2(gl_GlobalInvocationID.xy);
    if(!inFrame(p)) return;
    FilterSurface s=filterSurface(p);
    vec3 view=filterViewPosition(p);
    vec3 worldRay=mat3(gbufferModelViewInverse)*view;
    vec3 receiver=(gbufferPreviousModelView*vec4(viewToWorld(view)+cameraVelocity,1)).xyz;
    vec2 curJitter=vec2(0), jitter=vec2(0);float jitterDelta=0.0;
    #ifdef TAA_ENABLED
        curJitter=currentTaaJitterNdc();
        jitter=prevTaaJitterNdc();
        vec2 shift=abs(curJitter-jitter)*screenSize()*0.5;
        jitterDelta=max(shift.x,shift.y);
    #endif
    bool valid=s.z>0.0 && frameCounter>0 && all(equal(texelFetch(exposureTex,LIGHT_HISTORY_TEXEL,0).xyz,vec3(float(frameCounter),screenSize())));
    vec2 surfacePixel=projectPrevious(receiver,jitter);
    // Subtract inter-frame TAA jitter delta so static camera pixels truly measure camMotion == 0.
    vec2 motionPx=surfacePixel-vec2(p);
    #ifdef TAA_ENABLED
        motionPx-=0.5*(jitter-curJitter)*screenSize();
    #endif
    float camMotion=smoothstep(0.005,0.05,length(motionPx));
    Footprint surface=Footprint(ivec2(0),vec4(0),vec4(0));
    if(valid) surface=previousFootprint(surfacePixel,receiver,s,jitter,1.0);
    // A light edit invalidates both lobes' effective sample count, not
    // the surface correspondence needed for hit-distance reprojection.
    bool lightEdited=valid && localEmittersChanged(worldToVoxelCell(viewToWorld(view)));
    vec3 toEye=normalize(-worldRay), oldEye=normalize(-receiver);
    float noV=abs(dot(toEye,s.normal));
    float noVprev=abs(dot(mat3(gbufferPreviousModelView)*s.normal,oldEye));
    float stretch=min(1.0,pow((noVprev+0.001)/(noV+0.001),4.0));
    const vec2 legacyLimits=vec2(31.0,7.0);
    vec2 diffuseLimits=legacyLimits;
    #if DIFFUSE_HISTORY_MODE > 0
        diffuseLimits.x=128.0;
    #endif
    #if DIFFUSE_HISTORY_MODE == 2
        float relativeFps=1.0/(60.0*max(diffuseHistoryFrameTime,0.001));
        vec2 scaledFrames=round((diffuseLimits-1.0)*relativeFps);
        diffuseLimits=1.0+clamp(scaledFrames,vec2(1.0,0.0),vec2(254.0));
    #endif
    float cadence=15.0*clamp(0.01666/max(frameTime,0.0001),0.25,4.0);
    float inferred=mix(1.0/(1.0+cadence),0.5,jitterDelta*camMotion);
    vec4 slow,fast;
    #ifdef DIFFUSE_PATH_TRACING
        History diffuse=lookup(diffuseHistoryTex,surface,false);
        if(lightEdited) diffuse.slow.a=0.0;
        float diffCov=mix(smoothstep(0.0,0.002,diffuse.support),diffuse.support,camMotion);
        float coverage=diffCov*mix(0.1,1.0,stretch);
        float age=nextHistoryAge(diffuse.slow.a,coverage,diffuseLimits.x);
        float obs=age<=1.0 || diffuseField(p) ? 1.0 : inferred;
        #ifdef DENSE_LIGHT_INPUT
            // Preserve valid black. The moment pass reads only classified
            // observations, not the G-buffer or the receiver guide per tap.
            vec4 sampleDiffuse=s.z>0.0 ? texelFetch(colortex3,p,0) : vec4(0,0,0,-1);
            imageStore(diffuseWorkImg,workPixel(p,2),sampleDiffuse);
        #else
            vec4 sampleDiffuse=texelFetch(diffuseWorkTex,workPixel(p,2),0);
        #endif
        updateMeans(diffuse,sampleDiffuse,age,obs,1.0,diffuseLimits,slow,fast);
        imageStore(diffuseWorkImg,p,slow); imageStore(diffuseWorkImg,workPixel(p,1),fast);
    #endif
    #ifdef SPECULAR_REFLECTIONS
        #ifdef DENSE_LIGHT_INPUT
            vec4 observation=s.z>0.0 && s.rough>=0.0 ? texelFetch(colortex4,p,0) : vec4(0,0,0,-1);
            imageStore(glossWorkImg,workPixel(p,2),observation);
        #endif
        vec4 tracking=vec4(0.0);
        slow=vec4(0.0);fast=vec4(0.0);
        if(s.z>0.0 && s.rough>=0.0) {
            vec2 staticGlossLimits=mix(vec2(48.0,7.0),diffuseLimits,smoothstep(0.16,0.42,s.rough));
            #ifdef DENSE_LIGHT_INPUT
                vec4 value=observation;
            #else
                vec4 value=texelFetch(glossWorkTex,workPixel(p,2),0);
            #endif
            History real=lookup(glossHistoryTex,surface,true);
            float dominant=dominantFraction(s.rough,noV);
            vec3 D=normalize(mix(s.normal,reflect(-toEye,s.normal),dominant));
            float distance=max(value.a,0.0);
            float curvature=0.0;
            vec3 direction=mat3(gbufferPreviousModelView)*worldRay;
            vec2 parallax=surfacePixel-projectPrevious(direction,jitter);
            if(valid && dot(parallax,parallax)>0.01) {
                ivec2 delta=ivec2(round(normalize(parallax)));
                if(inFrame(p+delta)) {
                    FilterSurface n=filterSurface(p+delta);
                    vec3 adjacent=filterViewPosition(p+delta);
                    vec3 tangent=mat3(gbufferModelViewInverse)*(adjacent-view);
                    if(dot(s.face,n.face)>0.9 && abs(dot(tangent,s.face))<max(0.008,0.003*s.z))
                        curvature=dot(n.normal-s.normal,tangent)/max(dot(tangent,tangent),1e-8);
                }
            }
            // Stabilize virtual-reprojection distance with tracked history while responding faster during motion.
            float reprojDistance = (real.support > 0.1 && real.distances.y > 0.0 && distance > 0.0)
                ? mix(real.distances.y, distance, mix(0.20, 0.50, camMotion))
                : (distance > 0.0 ? distance : real.distances.y);
            float imageDistance=virtualImageDistance(reprojDistance,curvature,abs(dot(D,s.normal)),length(view),noV,dominant);
            vec2 virtualPixel=projectPrevious(receiver+normalize(direction)*imageDistance,jitter);
            float virtualParallax=length(virtualPixel-surfacePixel);
            // Only smooth glossy lobes carry a coherent virtual image; rougher surfaces stay on surface reprojection to avoid streaking.
            float virtualCoherence = 1.0 - smoothstep(0.10, 0.32, s.rough);
            History virt=real;
            if(valid && virtualCoherence>0.01 && virtualParallax>0.01) virt=lookup(glossHistoryTex,previousFootprint(virtualPixel,receiver,s,jitter,0.0),true);
            float aperture=max(0.005,s.rough*s.rough);
            float lobePixels=max(0.25,0.5*screenSize().y*gbufferProjection[1][1]*aperture*reflectionFraction(reprojDistance,length(view)));
            // Penalize surface-locked history whenever virtual parallax outruns the lobe footprint (even on rough surfaces).
            float slipPenalty=exp(-virtualParallax/max(lobePixels,0.35));
            // Normalized bilinear history is already valid once >=1 matching tap survives; keep subpixel
            // TAA jitter from resetting history on small reflective patches surrounded by matte surfaces.
            float realCoverage=smoothstep(0.0,mix(0.0005,0.08,camMotion),real.support);
            // Rotation moves the footprint on screen without moving a reflection
            // across its receiver. Limit history by motion in units of the lobe.
            float alignment=exp(-max(0.0,1.0-dot(normalize(-direction),oldEye))/(aperture*aperture));
            float relativeMotion=1.0-alignment*slipPenalty;
            vec2 glossLimits=mix(staticGlossLimits,vec2(24.0,7.0),relativeMotion);
            float surfaceConfidence=realCoverage*alignment*slipPenalty;
            float prevTrackedDist = virt.distances.y > 0.0 ? virt.distances.y : virt.distances.x;
            float oldDistance=virtualImageDistance(prevTrackedDist,curvature,abs(dot(D,s.normal)),length(view),noV,dominant);
            vec2 oldHitPixel=projectPrevious(receiver+normalize(direction)*oldDistance,jitter);
            float historyConsistency=abs(reflectionFraction(reprojDistance,length(view))-reflectionFraction(prevTrackedDist,length(view)));
            // Hit-distance noise only invalidates virtual reprojection when translational parallax separates it from surface reprojection.
            float parallaxGate=smoothstep(0.005,0.15,virtualParallax);
            float virtCoverage=smoothstep(0.0,mix(0.0005,0.08,camMotion),virt.support);
            float virtualConfidence=virtCoverage*mix(1.0,exp(-historyConsistency/max(0.10,aperture)),parallaxGate)*(1.0-smoothstep(0.0,lobePixels+0.5,length(oldHitPixel-virtualPixel)));
            float blend=dominant*virtualCoherence*min(1.0,virtualConfidence/max(surfaceConfidence,1e-5));
            // Only the history at the reprojected reflection counts as evidence.
            float confidence=mix(surfaceConfidence,virtualConfidence,blend);
            float previousAge=lightEdited ? 0.0 : mix(real.slow.a,virt.slow.a,blend);
            float glossAge=nextHistoryAge(previousAge,confidence*mix(0.1,1.0,stretch),glossLimits.x);
            float obs=glossAge<=1.0 || glossTraced(p) ? 1.0 : inferred;
            vec4 vSlow,vFast;
            updateMeans(real,value,glossAge,obs,surfaceConfidence,glossLimits,slow,fast);
            updateMeans(virt,value,glossAge,obs,virtualConfidence,glossLimits,vSlow,vFast);
            slow=mix(slow,vSlow,blend);fast=mix(fast,vFast,blend);
            float tracked=mix(real.distances.y,virt.distances.y,blend);
            float distBlend = tracked > 0.0 ? clamp(0.15 + 0.35 * (1.0 - confidence), 0.15, 0.50) : 1.0;
            tracking=vec4(reprojDistance, distance > 0.0 ? mix(tracked,distance,distBlend) : tracked, confidence, relativeMotion);
        }
        #ifdef ENTITY_REFLECTION_HISTORY
            else if (s.z > 0.0 && texelFetch(colortex4, p, 0).a >= 0.0) {
                tracking.xy = texelFetch(glossWorkTex, glossHitPixel(p), 0).xy;
                tracking.z = any(notEqual(tracking.xy, vec2(0.0))) ? -1.0 : 0.0;
            }
        #endif
        imageStore(glossHistoryImg,workPixel(p,2+(frameCounter&1)),tracking);
        imageStore(glossWorkImg,p,slow);imageStore(glossWorkImg,workPixel(p,1),fast);
    #endif
}
