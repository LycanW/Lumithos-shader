#ifndef LUMI_INTEGRATE_AIR_GLSL
#define LUMI_INTEGRATE_AIR_GLSL

#include "/lib/environment/AirPath.glsl"

#ifdef LUMI_AIR_PATH
#ifdef LUMI_FOG_TERRAIN_GRID
// Bilinear filtering of coverage-weighted heights avoids pulling zero-height
// samples into the fog volume where a column has no terrain observation.
float sampleValleyMedium(vec3 relPos) {
    // fogRange plus the camera's eight-block cell offset fits in the
    // grid with a full bilinear border. The grid has no wrapping.
    vec2 uv = (fogGridPosition(relPos.xz) + vec2(fogLayerOrigin)) / vec2(frameAtlasSize);
    vec4 field = textureLod(exposureTex, uv, 0.0);
    float h = relPos.y * field.w - field.x;
    float above = h / max(field.w, 0.01);
    float fraction = h / max(field.y, 0.01 * field.w + 1e-12);
    float density = field.z * smoothstep(-0.35, 0.85, above) * (1.0 - smoothstep(0.18, 1.0, fraction));
    return field.w >= 0.01 ? density : 0.0;
}
#endif

#ifdef IRIS_FEATURE_SEPARATE_HARDWARE_SAMPLERS
uniform sampler2DShadow shadowtex0HW;
uniform sampler2DShadow shadowtex1HW;
#endif

// 2x2 bilinear shadow visibility with stained-glass tinting and smooth shadow-edge fade.
vec3 fogShadowVisibility(vec3 relPos, vec3 rawShadowClip, float distFromCam, vec3 lightDir, float bias, float invShadowRes) {
    vec3 vis = vec3(1.0);
    if (distFromCam < shadowDistance) {
        vec3 sp = vec3(distortShadowXY(rawShadowClip.xy), rawShadowClip.z * 0.5) * 0.5 + 0.5;
        float coverage = 1.0 - smoothstep(0.45, 0.5, maxOf(abs(sp - 0.5)));
        coverage *= 1.0 - smoothstep(0.85 * shadowDistance, shadowDistance, distFromCam);
        if (coverage > 0.0) {
            float ref = sp.z - bias;
            // All-geometry depth is never behind opaque depth. Their
            // filtered visibility difference is the translucent coverage.
            #ifdef IRIS_FEATURE_SEPARATE_HARDWARE_SAMPLERS
                float allVis = textureLod(shadowtex0HW, vec3(sp.xy, ref), 0.0);
                float opaqueVis = textureLod(shadowtex1HW, vec3(sp.xy, ref), 0.0);
            #else
                vec2 p = sp.xy * float(shadowMapResolution) - 0.5;
                vec2 f = fract(p);
                vec2 uv = (floor(p) + 1.0) * invShadowRes;
                float allVis = shadowGatherBilinear(step(vec4(ref), textureGather(shadowtex0, uv, 0)), f);
                float opaqueVis = shadowGatherBilinear(step(vec4(ref), textureGather(shadowtex1, uv, 0)), f);
            #endif
            vec3 shadowCol = vec3(opaqueVis);
            if (opaqueVis > allVis) {
                vec4 sc = textureLod(shadowcolor0, sp.xy, 0.0);
                if (sc.a >= 0.05) {
                    vec3 tint = evalGlassTransmittance(sc.rgb, sc.a);
                    shadowCol = shadowTransmission(opaqueVis, opaqueVis - allVis, tint);
                }
            }
            vis = mix(vec3(1.0), shadowCol, coverage);
        }
    }
    #if defined(VOLUMETRIC_CLOUDS) && defined(CLOUD_SHADOWS)
        vis *= evalCloudShadow(relPos, lightDir);
    #endif
    return vis;
}

struct AirRay {
    vec3 dir;
    vec3 light;
    AirSource base;
    float span;
    float jitter;
    vec3 shadowOrigin;
    vec3 shadowDir;
    vec3 mistSky;
    vec3 mistSun;
    vec2 mistBounds;
    bool sunlit;
};

AirRay airCameraRay(ivec2 px) {
    vec2 uv = (vec2(px) + 0.5) * texelSize();
    vec3 viewRay = normalize(screenToView(vec3(uv, 0.5)));
    vec3 dir = normalize(mat3(gbufferModelViewInverse) * viewRay);
    vec3 lightDir = getShadowLightDir();
    float skyAccess = smoothstep(0.0, 1.0, smoothedEyeLightmap().y);
    float span = airSpan(px, -viewRay.z);
    #ifdef TAA_ENABLED
        float jitter = sampleBlueNoiseRG(px, frameCounter).x;
    #else
        float jitter = (float(bayer256(px)) + 0.5) * (1.0 / 256.0);
    #endif
    vec3 origin = shadowRawClip(gbufferModelViewInverse[3].xyz);
    vec3 stepClip = mat3(shadowProjection) * (mat3(shadowModelView) * dir);
    vec3 mistSky = vec3(0.0);
    vec3 mistSun = vec3(0.0);
    vec2 bounds = vec2(0.0);
    #ifdef LUMI_FOG_TERRAIN_GRID
        mistSky = frameIrradiance(2, IRRADIANCE_OPEN).rgb * (INV_PI * skyAccess);
        mistSun = getDirectLightColor() * atmoMiePhase(dot(dir, lightDir), 1.0);
        bounds = vec2(float(FOG_BOTTOM), float(FOG_TOP));
    #endif
    return AirRay(dir, lightDir, airSource(dir, lightDir, skyAccess), span, jitter,
                  origin, stepClip, mistSky, mistSun, bounds, maxOf(getDirectLightColor()) > 1e-5);
}

// Fetch visibility and density independently of the integration step. Two
// neighbouring samples can share one exact integral only if both agree.
vec4 airMedium(AirRay ray, float t) {
    vec3 pos = gbufferModelViewInverse[3].xyz + ray.dir * t;
    vec3 vis = vec3(1.0);
    if (ray.sunlit) {
        vis = fogShadowVisibility(pos, ray.shadowOrigin + ray.shadowDir * t, t, ray.light,
                                  shadowTapBias(), 1.0 / float(shadowMapResolution));
    }
    float mist = 0.0;
    #ifdef LUMI_FOG_TERRAIN_GRID
        if (pos.y >= ray.mistBounds.x && pos.y <= ray.mistBounds.y && t < fogRange) {
            mist = sampleValleyMedium(pos) * (1.0 - smoothstep(188.0, fogRange, t));
        }
    #endif
    return vec4(vis, mist);
}

vec3 airCell(AirRay ray, vec4 medium, float start, float end, inout float mistDepth) {
    float ds = end - start;
    float mist = medium.a;
    vec3 direct = ray.base.direct + ray.mistSun * (mist * exp(-mist * 8.0));
    vec3 ambient = ray.base.ambient + ray.mistSky * mist;
    // Integral of exp(-tau) = ds * T(mid) * sinh(x)/x, x = sigma*ds/2.
    vec3 tau = (ray.base.extinction + mist) * ds;
    vec3 halfT = exp(-ray.base.extinction * (0.5 * (start + end)) - (mistDepth + 0.5 * mist * ds));
    vec3 w = tau * tau;
    vec3 integral = halfT * ds * (1.0 + w * (1.0 / 24.0 + w * (1.0 / 1920.0 + w * (1.0 / 322560.0))));
    mistDepth += mist * ds;
    return integral * (ambient + direct * medium.rgb);
}

layout(rgba16f) uniform writeonly image2D taaHistImg;
layout(rgba16f) uniform writeonly image2D diffuseWorkImg;
layout(rgba16f) uniform writeonly image2D scratchImg;

void storeAirPath(ivec2 px) {
    AirRay ray = airCameraRay(px);
    vec3 scatter = vec3(0.0);
    float mistDepth = 0.0;
    float start = 0.0;
    for (int k = 0; k < airIntervals; ++k) {
        float mid = airBoundary(ray.span, 2 * k + 1);
        float end = airBoundary(ray.span, 2 * k + 2);
        vec4 left = airMedium(ray, mix(start, mid, ray.jitter));
        vec4 right = airMedium(ray, mix(mid, end, ray.jitter));
        bool split = left != right;
        if (split) {
            scatter += airCell(ray, left, start, mid, mistDepth);
            imageStore(taaHistImg, airKnotCoord(px, k), vec4(scatter, mistDepth));
        }
        scatter += airCell(ray, right, split ? mid : start, end, mistDepth);
        vec4 value = vec4(scatter, mistDepth);
        // L and mist depth are nonnegative. The sign marks a stored
        // midpoint. A prefix identically zero needs no subdivision.
        if (split) value = -value;
        if (k == airIntervals - 1) imageStore(scratchImg, airEndCoord(px), value);
        #ifndef TAA_ENABLED
            else if (k >= 4) imageStore(taaHistImg, airKnotCoord(px, airIntervals + k - 4), value);
        #endif
        else imageStore(diffuseWorkImg, airPrefixCoord(px, k), value);
        start = end;
    }
}
#endif

#endif
