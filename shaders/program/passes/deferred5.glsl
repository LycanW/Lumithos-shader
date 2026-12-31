#include "/program/IrisBindings.glsl"
#include "/lib/history/GuideLayout.glsl"
#include "/lib/frame/Projection.glsl"
#include "/lib/denoise/LightFilter.glsl"
#include "/lib/history/SurfaceGuide.glsl"
#include "/lib/lighting/EmitterUpdates.glsl"
#include "/lib/history/ReflectionPose.glsl"
#include "/lib/history/HistoryValidity.glsl"
#if DIFFUSE_HISTORY_MODE == 2
uniform float diffuseHistoryFrameTime;
#endif

layout(local_size_x = 8, local_size_y = 8) in;
uniform sampler2D prevGuideTex, exposureTex;
layout(rgba16f) uniform writeonly image2D diffuseWorkImg;
#ifdef SPECULAR_REFLECTIONS
layout(rgba16f) uniform writeonly image2D glossWorkImg, glossHistoryImg;
#endif

#include "/lib/denoise/TemporalLight.glsl"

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
    bool valid=s.z>0.0 && lightHistoryValid(exposureTex, frameCounter);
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
                tracking = trackReflectionPose(glossWorkTex, p);
            }
        #endif
        imageStore(glossHistoryImg,glossTrackingPixel(p, frameCounter),tracking);
        imageStore(glossWorkImg,p,slow);imageStore(glossWorkImg,workPixel(p,1),fast);
    #endif
}
