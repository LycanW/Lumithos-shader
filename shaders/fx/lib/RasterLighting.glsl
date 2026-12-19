#ifndef LIB_RASTER_LIGHTING_GLSL
#define LIB_RASTER_LIGHTING_GLSL

#include "/fx/lib/DistantDepth.glsl"

uniform sampler2D handSkyIrradianceTex;

vec3 diffuseSkyForNormal(vec3 normal, int row) {
    vec3 weight = normal * normal;
    ivec3 face = ivec3(0, 2, 4) + ivec3(lessThan(normal, vec3(0.0)));
    return weight.x * texelFetch(handSkyIrradianceTex, ivec2(face.x, row), 0).rgb
         + weight.y * texelFetch(handSkyIrradianceTex, ivec2(face.y, row), 0).rgb
         + weight.z * texelFetch(handSkyIrradianceTex, ivec2(face.z, row), 0).rgb;
}

float skyVisForNormal(vec3 normal) {
    vec3 weight = normal * normal;
    ivec3 face = ivec3(0, 2, 4) + ivec3(lessThan(normal, vec3(0.0)));
    return saturate(weight.x * texelFetch(handSkyIrradianceTex, ivec2(face.x, 0), 0).a
                  + weight.y * texelFetch(handSkyIrradianceTex, ivec2(face.y, 0), 0).a
                  + weight.z * texelFetch(handSkyIrradianceTex, ivec2(face.z, 0), 0).a);
}

// With vanilla smooth lighting off, a whole block face can have one lightmap
// value. Interpolate the field on the world-space face grid, not across image
// edges. Missing, off-plane and occluded neighbours keep the original sample.
vec2 rasterFaceLightmap(GBufferMat mat, vec3 worldPos, vec3 viewPos, ivec2 res, vec2 jitterNdc) {
    vec2 local = vec2(mat.blockLight, mat.skyLight);
    if (!mat.gridLightmapFace) return local;
    vec3 axis = abs(mat.geoNormal);

    vec3 tangent = axis.x > 0.9999 ? vec3(0, 0, 1) : vec3(1, 0, 0);
    vec3 bitangent = axis.y > 0.9999 ? vec3(0, 0, 1) : vec3(0, 1, 0);
    vec3 blockPos = worldPos + cameraPositionFract;
    vec2 fraction = fract(vec2(dot(blockPos, tangent), dot(blockPos, bitangent)) - 0.5);
    vec3 viewNormal = mat3(gbufferModelView) * mat.geoNormal;
    vec2 result = local;
    for (int i = min(frameCounter, 0); i < 4; ++i) {
        vec2 offset = vec2(i & 1, i >> 1) - fraction;
        vec3 target = viewPos + mat3(gbufferModelView) * (tangent * offset.x + bitangent * offset.y);
        vec4 clip = gbufferProjection * vec4(target, 1.0);
        if (clip.w <= near) continue;
        vec2 uv = 0.5 + 0.5 * (clip.xy / clip.w + jitterNdc);
        if (any(lessThan(uv, vec2(0.0))) || any(greaterThanEqual(uv, vec2(1.0)))) continue;

        ivec2 q = ivec2(uv * vec2(res));
        float depth = texelFetch(depthtex1, q, 0).r;
        if (depth >= 0.999999) continue;
        vec2 ndc = (vec2(q) + 0.5) * (2.0 / vec2(res)) - 1.0 - jitterNdc;
        vec3 samplePos = fastScreenToViewNdc(ndc, depth);
        if (abs(dot(viewNormal, samplePos - viewPos)) > 0.04) continue;
        uvec2 surface = texelFetch(colortex2, q, 0).rg;
        vec4 neighbour = unpackUnorm4x8(surface.y);
        if (neighbour.w < 0.5 || dot(unpackNormal16(surface.x & 65535u), mat.geoNormal) < 0.999) continue;
        vec2 weight = 1.0 - abs(offset);
        result += weight.x * weight.y * (neighbour.xy - local);
    }
    return saturate(result);
}

// GTAO on the opaque depth buffer. In each half-slice integrate the part of
// the cosine-weighted hemisphere hidden between the surface tangent and the
// depth horizon. An empty slice removes neither light nor directional moment.
float rasterGTAO(ivec2 px, ivec2 res, vec3 viewPos, vec3 geoNormal, vec2 jitterNdc, out vec3 bentNormal) {
    const float radius = 3.0; // blocks
    const int slices = 2;
    const int steps = 4;
    vec3 normal = mat3(gbufferModelView) * geoNormal;
    vec3 viewer = normalize(-viewPos);
    float normalView = max(dot(normal, viewer), 0.0001);
    float radiusPx = min(96.0, radius * 0.5 * float(res.y) * gbufferProjection[1][1] / -viewPos.z);
    bentNormal = geoNormal;
    if (radiusPx < 1.0) return 1.0;
    #ifdef TAA_ENABLED
        vec2 noise = stbn2D(px, frameCounter, 22u);
    #else
        vec2 noise = vec2(0.25, 0.5);
    #endif

    float blocked = 0.0;
    vec3 blockedMoment = vec3(0.0);
    for (int slice = min(frameCounter, 0); slice < slices; ++slice) {
        float angle = (float(slice) + noise.x) * (PI / float(slices));
        vec2 screenAxis = vec2(cos(angle), sin(angle));
        vec3 axis = vec3(screenAxis, 0.0);
        axis = normalize(axis - viewer * dot(viewer, axis));
        for (int side = -1 + min(frameCounter, 0); side <= 1; side += 2) {
            vec3 tangent = float(side) * axis;
            float normalTangent = dot(normal, tangent);
            float openCos = -normalTangent / length(vec2(normalView, normalTangent));
            float horizonCos = openCos;
            for (int stepIndex = min(frameCounter, 0); stepIndex < steps; ++stepIndex) {
                float u = (float(stepIndex) + noise.y) / float(steps);
                float offset = max(1.0, u * u * radiusPx);
                ivec2 q = px + ivec2(round(float(side) * screenAxis * offset));
                if (any(lessThan(q, ivec2(0))) || any(greaterThanEqual(q, res))) break;
                vec3 samplePos;
                #ifdef LOD_MOD_ACTIVE
                    if (!opaqueSceneView(q, samplePos)) continue;
                #else
                    float depth = texelFetch(depthtex1, q, 0).r;
                    if (depth >= 0.999999) continue;
                    vec2 ndc = (vec2(q) + 0.5) * (2.0 / vec2(res)) - 1.0 - jitterNdc;
                    samplePos = fastScreenToViewNdc(ndc, depth);
                #endif
                vec3 delta = samplePos - viewPos;
                float distanceToTap = length(delta);
                if (distanceToTap >= radius || dot(delta, normal) <= 0.02) continue;
                if (-samplePos.z < 2.5 && (texelFetch(colortex1, q, 0).g & (1u << 24u)) != 0u) continue;
                float falloff = 1.0 - smoothstep(0.25 * radius, radius, distanceToTap);
                float sampleCos = clamp(dot(viewer, delta) / distanceToTap, -1.0, 1.0);
                horizonCos = max(horizonCos, mix(openCos, sampleCos, falloff));
            }
            if (horizonCos <= openCos) continue;
            vec2 c = clamp(vec2(openCos, horizonCos), -1.0, 1.0);
            vec2 s = sqrt(max(1.0 - c * c, vec2(0.0)));
            vec2 h = acos(c);
            // Twice the integral of dot(N, direction(theta)) * sin(theta).
            vec2 integral = normalView * s * s + normalTangent * (h - s * c);
            float lost = max(integral.x - integral.y, 0.0);
            blocked += lost;
            // Midpoint direction of the blocked arc approximates its first moment.
            blockedMoment += lost * (viewer * cos(0.5 * (h.x + h.y)) + tangent * sin(0.5 * (h.x + h.y)));
        }
    }
    float invSides = 0.5 / float(slices);
    vec3 visibleMoment = normal - (1.5 * invSides) * blockedMoment;
    visibleMoment += normal * max(0.05 - dot(visibleMoment, normal), 0.0);
    bentNormal = normalize(mat3(gbufferModelViewInverse) * visibleMoment);
    return saturate(1.0 - blocked * invSides);
}

// Jimenez et al. 2016 multi-bounce ambient occlusion energy compensation:
// restores bounced colored light inside corners and foliage instead of crushing to black.
vec3 gtaoMultiBounce(float visibility, vec3 albedo) {
    vec3 a =  2.0404 * albedo - 0.3324;
    vec3 b = -4.7951 * albedo + 0.6417;
    vec3 c =  2.7552 * albedo + 0.6903;
    return max(vec3(visibility), ((visibility * a + b) * visibility + c) * visibility);
}

vec3 rasterSkyLighting(vec3 normal, float skyLight) {
    vec3 sky = diffuseSkyForNormal(normal, 1);
    #ifdef LUMITHOS_OVERWORLD
        // Open-sky samples cover only the upper hemisphere. Approximate a
        // neutral diffuse ground return for undersides and the lower half of
        // vertical faces. A sealed room still receives no exterior light.
        vec3 upSky = texelFetch(handSkyIrradianceTex, ivec2(2, 1), 0).rgb;
        sky += upSky * (0.18 * 0.5 * (1.0 - normal.y));
        sky *= smoothstep(0.0, 1.0, skyLight);
    #endif
    return sky;
}

vec3 rasterBlockLighting(float blockLight) {
    // Vanilla stores intensity, not emitter colour. Preserve zero in darkness.
    float falloff = exp2(13.5 * (blockLight - 1.0)) - exp2(-13.5);
    return vec3(1.0, 0.62, 0.32) * (0.041 * falloff);
}

#endif
