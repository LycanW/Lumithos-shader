#include "/program/IrisBindings.glsl"
#include "/lib/denoise/LightFilter.glsl"
#include "/lib/sampling/GlossLobe.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
layout(rgba16f) uniform writeonly image2D diffuseWorkImg;
#ifdef SPECULAR_REFLECTIONS
layout(rgba16f) uniform writeonly image2D glossWorkImg;
#endif

// Reconstruct existing samples on a rotating equal-area disk.
const int LIGHT_SPIRAL_TAPS = 8;

bool measuredHitDistance(float d) {
    return d > 0.0 && d < 65504.0;
}

bool readLightSpiralTap(sampler2D source, ivec2 p, int i, mat2 rotation, float radius,
                        bool glossy, out ivec2 q, out vec4 value, out float radial) {
    radial = (float(i) + 0.5) / float(LIGHT_SPIRAL_TAPS);
    float angle = float(i) * 2.39996323;
    vec2 tap = sqrt(radial) * vec2(cos(angle), sin(angle));
    q = p + ivec2(round(radius * (rotation * tap)));
    if (!(glossy ? glossTraced(q) : diffuseField(q))) q.x += (i & 1) * 2 - 1;
    if (!inFrame(q) || all(equal(q, p))) return false;
    value = texelFetch(source, q, 0);
    return !(value.a < 0.0);
}

vec4 prepareLight(ivec2 p, FilterSurface s, FilterPlane plane, sampler2D source, bool glossy, vec3 viewPos, mat2 rotation) {
    if (s.z <= 0.0 || (glossy && s.rough < 0.0)) return vec4(0,0,0,-1);
    vec4 center = texelFetch(source,p,0);
    if (center.a < 0.0) {
        vec4 sum = vec4(0.0), fbSum = vec4(0.0);
        float weight = 0.0, fbWeight = 0.0;
        const ivec2 offs[4] = ivec2[4](ivec2(-1,0), ivec2(1,0), ivec2(0,-1), ivec2(0,1));
        for (int k=0; k<4; ++k) {
            ivec2 q = p + offs[k];
            if (!inFrame(q)) continue;
            vec4 v = texelFetch(source,q,0);
            if (v.a < 0.0) continue;
            FilterSurface n = filterSurface(q);
            float w = filterTapWeight(s, n, plane, offs[k], glossy);
            if (glossy) {
                // Fallback for 1px normal-mapped block bevels on the same geometric face & roughness
                if (n.z > 0.0 && n.rough >= 0.0 && dot(s.face, n.face) > 0.9) {
                    float fw = exp(-abs(s.rough - n.rough) / max(s.rough, 0.12)) * exp(-abs(n.z - s.z) / max(0.05, s.z * 0.05));
                    fbSum += fw * v;
                    fbWeight += fw;
                }
            }
            sum += w*v;
            weight += w;
        }
        if (weight > 1e-5) center = sum / weight;
        else if (fbWeight > 1e-5) center = fbSum / fbWeight;
        else return vec4(0,0,0,-1);
    }
    float pixelSize = 2.0*s.z / (gbufferProjection[1][1]*screenSize().y);
    float frustum = pixelSize * min(screenSize().x,screenSize().y);
    float d = center.a == 0.0 ? 1.0 : center.a;
    float radius = 30.0 * min(1.0,d/frustum);
    #if defined(SPECULAR_REFLECTIONS) && SPECULAR_LOBE_MODE != 0
        bool reuseTail = glossy && measuredHitDistance(center.a);
        mat3 viewToLobe;
        vec2 invTailWidth;
        vec3 faceView;
    #endif
    if (glossy) {
        vec3 toEye = normalize(-(mat3(gbufferModelViewInverse)*viewPos));
        float cosine = abs(dot(s.normal,toEye));
        float dominant = dominantFraction(s.rough,cosine);
        float noD = abs(dot(s.normal,normalize(mix(s.normal,reflect(-toEye,s.normal),dominant))));
        float curve = pow(s.rough,0.25) * (1.0-exp2(-200.0*s.rough*s.rough));
        float lobe = d * noD * s.rough*s.rough / (pixelSize * (1.0 + d*dominant/s.z));
        #if SPECULAR_LOBE_MODE == 0
            float maxPrepR = mix(14.0, 26.0, smoothstep(0.25, 0.55, s.rough));
            radius = min(lobe, maxPrepR * curve * min(1.0,d*noD/frustum));
        #else
            radius = min(lobe, 50.0 * curve * min(1.0,d*noD/frustum));
        #endif
        #if defined(SPECULAR_REFLECTIONS) && SPECULAR_LOBE_MODE != 0
            if (reuseTail) {
                vec3 normal = s.normal;
                float noV = dot(normal,toEye);
                if (noV < 0.05) normal = normalize(normal + toEye * (0.05 - noV));
                noV = max(dot(normal,toEye),0.05);
                float tailWidth = 2.0 * GLOSS_TAIL_WIDTH * s.rough * s.rough;
                invTailWidth = 1.0 / max(tailWidth * vec2(noV,1.0),vec2(1e-4));
                viewToLobe = transpose(mat3(gbufferModelView) * glossLobeBasis(reflect(-toEye,normal),toEye));
                faceView = mat3(gbufferModelView) * s.face;
                // Reuse the existing taps across a wider footprint of the virtual reflection.
                radius = min(5.5 * GLOSS_TAIL_WIDTH * lobe, 160.0 * curve * min(1.0,d*noD/frustum));
            }
        #endif
    }
    if (center.a == 0.0) radius = max(radius,1.0);
    #if defined(SPECULAR_REFLECTIONS) && SPECULAR_LOBE_MODE == 0
    if (glossy) {
        // Single-pass hit-consistent specular preparation: keeps a compact pre-filter footprint,
        // rejects cross-depth firefly bleed, and outputs a stable weighted hit distance for virtual reprojection.
        vec3 sumRgb = center.rgb;
        float total = 1.0;
        bool measured = measuredHitDistance(center.a);
        float distSum = measured ? center.a : 0.0;
        float distW = measured ? 1.0 : 0.0;
        for (int i = 0; i < LIGHT_SPIRAL_TAPS; ++i) {
            ivec2 q;
            vec4 v;
            float radial;
            if (!readLightSpiralTap(source, p, i, rotation, radius, true, q, v, radial)) continue;
            float gw = filterTapWeight(s, filterSurface(q), plane, q-p, true) * exp(-2.0 * radial);
            if (gw <= 1e-4) continue;
            float w = gw;
            if (center.a > 0.0 && v.a > 0.0) {
                float dScale = max(0.15, max(center.a, v.a) * 0.30);
                w *= exp(-abs(center.a - v.a) / dScale);
            }
            // Prevent extreme single-ray neighbor fireflies from bleeding into dark pixels.
            float vY = luma(v.rgb), cY = luma(center.rgb);
            float bleedCap = max(cY * 8.0 + 0.5, 1.5);
            if (vY > bleedCap) w *= bleedCap / vY;
            sumRgb += w * v.rgb;
            total += w;
            if (measuredHitDistance(v.a)) {
                distSum += gw * v.a;
                distW += gw;
            }
        }
        return vec4(sumRgb / total, distW > 1e-4 ? (distSum / distW) : (center.a > 0.0 ? center.a : 0.0));
    }
    #endif
    vec4 sum = center;
    float total=1.0, nearest=center.a > 0.0 ? center.a : 65504.0;
    bool haveHit = center.a > 0.0;
    for (int i = 0; i < LIGHT_SPIRAL_TAPS; ++i) {
        ivec2 q;
        vec4 v;
        float radial;
        if (!readLightSpiralTap(source, p, i, rotation, radius, glossy, q, v, radial)) continue;
        float w = filterTapWeight(s, filterSurface(q), plane, q-p, glossy);
        #if defined(SPECULAR_REFLECTIONS) && SPECULAR_LOBE_MODE != 0
            if (reuseTail) {
                if (w <= 1e-5 || v.a <= 0.0 || v.a >= 65504.0) continue;
                vec3 toHit = texelFetch(glossWorkTex,glossHitPixel(q),0).xyz - viewPos;
                vec3 angular = viewToLobe * toHit;
                if (angular.z <= 1e-4 || dot(faceView,toHit) <= 0.0) continue;
                vec2 offset = angular.xy * invTailWidth / angular.z;
                float distanceRatio = min(center.a,v.a) / max(center.a,v.a);
                w *= exp(-0.5 * dot(offset,offset)) * pow(distanceRatio,4.0);
            } else
        #endif
        {
            w *= exp(-2.0*radial);
        }
        if (glossy && w>0.01 && v.a>0.0) { nearest=min(nearest,v.a); haveHit=true; }
        #if defined(SPECULAR_REFLECTIONS) && SPECULAR_LOBE_MODE != 0
            if (!reuseTail)
        #endif
        if (center.a>0.0) w *= mix(0.2,1.0,exp(-abs(center.a-v.a)/max(0.01,center.a/9.0)));
        sum += w*v;
        total += w;
    }
    vec4 value = sum/total;
    #if defined(SPECULAR_REFLECTIONS) && SPECULAR_LOBE_MODE != 0
        if (reuseTail) value.rgb = mix(center.rgb,value.rgb,GLOSS_TAIL_MASS);
    #endif
    if (glossy) value.a = haveHit ? nearest : 0.0;
    return value;
}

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
