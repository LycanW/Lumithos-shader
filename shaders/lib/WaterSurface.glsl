#ifndef LIB_WATER_SURFACE_GLSL
#define LIB_WATER_SURFACE_GLSL
#include "/fx/lib/WaterVolume.glsl"
#include "/lib/TranslucentSSR.glsl"

float waterSampleFootprint(vec3 viewPos, vec3 eyeRay, vec3 geoNormal) {
    float pxStep = max(abs(gbufferProjectionInverse[0][0]) * texelSize().x,
                       abs(gbufferProjectionInverse[1][1]) * texelSize().y) * 2.0;
    float width = pxStep * (-viewPos.z) / max(abs(dot(eyeRay, geoNormal)), 0.05);
    return 1.0 - smoothstep(0.25, 2.0, width);
}

#ifndef STAGE_COMPUTE
// Position/w and 1/w are linear on the triangle. Sample the wave at the
// unjittered pixel centre; coverage and scene depth retain their AA samples.
vec3 waterSamplePosition(vec3 pos, out float detailWeight) {
    vec4 plane = vec4(pos, 1.0) * gl_FragCoord.w;
    vec4 dx = dFdx(plane);
    vec4 dy = dFdy(plane);
    #ifdef TAA_ENABLED
        vec2 jitter = getTaaJitterPx(frameCounter);
        vec4 delta = dx * jitter.x + dy * jitter.y;
        // A pixel intersecting the horizon can have its centre above the plane.
        if (delta.w < -0.75 * plane.w) delta *= -0.75 * plane.w / delta.w;
        plane += delta;
        pos = plane.xyz / plane.w;
    #endif
    // Derivative of the perspective quotient, in blocks across one render pixel.
    // A zoomed view can still resolve a distant wave at full strength.
    float width = max(length(dx.xz - pos.xz * dx.w), length(dy.xz - pos.xz * dy.w)) / plane.w;
    detailWeight = 1.0 - smoothstep(0.25, 2.0, width);
    return pos;
}
#endif

vec3 waterSurfaceNormal(vec3 surface, vec3 geoNormal, vec3 toEye, float detailWeight) {
    vec3 eyeRay = normalize(surface - gbufferModelViewInverse[3].xyz);
    vec3 wavePos = evalWaterParallax(waterWorldPosition(surface), eyeRay, geoNormal.y, detailWeight);
    // Fade only the slope of the original waves. Keep some ripple in reflections
    // after the apparent displacement becomes smaller than a pixel.
    float slopeScale = mix(0.30, 1.0, detailWeight);
    return stabilizeWaterNormal(evalWaterNormal(wavePos, geoNormal, slopeScale), geoNormal, toEye);
}

#if !defined(SPECULAR_REFLECTIONS) || !defined(SPECULAR_SSR)
// Underwater boundary fallback when the main screen-space tracer is disabled.
bool waterBoundaryReceiver(vec3 view, vec3 dir, vec3 entryNormal, float estimate, out vec2 hitUV, out float hitDist) {
    ivec2 res = renderRes();
    vec3 viewDir = mat3(gbufferModelView) * dir;
    vec3 viewNormal = mat3(gbufferModelView) * entryNormal;
    float t = estimate;
    for (int i = 0; i < 3; ++i) {
        vec3 p = view + viewDir * t;
        if (p.z >= -near) break;
        vec2 uv = viewToScreen(p).xy;
        if (any(lessThan(uv, vec2(0.0))) || any(greaterThanEqual(uv, vec2(1.0)))) break;
        ivec2 px = ivec2(uv * vec2(res));
        vec4 guide = texelFetch(prevGuideTex, px + prevGuideOffset(frameCounter), 0);
        if (guide.w <= 0.0) break;
        vec2 center = (vec2(px) + 0.5) / vec2(res);
        vec3 cameraRay = screenToView(vec3(center, 0.5));
        vec3 toFace = cameraRay * (guide.w / -cameraRay.z) - view;
        if (dot(toFace, viewNormal) >= -0.001) break;
        vec3 n = mat3(gbufferModelView) * unpackNormal16(uint(guide.x));
        float facing = -dot(viewDir, n);
        if (facing < 0.001) break;
        t = -dot(toFace, n) / facing;
        if (t <= 0.0 || t > deepWaterDistance) break;
        vec3 hit = view + viewDir * t;
        if (hit.z >= -near) break;
        vec2 at = viewToScreen(hit).xy * vec2(res);
        if (all(equal(floor(at), vec2(px)))) {
            hitUV = at / vec2(res);
            hitDist = t;
            return true;
        }
    }
    return false;
}
#endif

// From air, transmit the opaque colour already behind this pixel. Waves
// change its Fresnel weight and the reflected ray, never its screen position.
void waterLookingIn(vec3 pos, vec3 eyeRay, float path, WaterMedium medium, out vec3 T, out vec3 L) {
    waterSegment(pos, eyeRay, path >= 0.0 ? path : deepWaterDistance, 0.0, medium, T, L);
    if (path < 0.0) T = vec3(0.0);
}

vec3 immersedRayColor(vec3 color, vec3 pos, vec3 dir, float dist, WaterMedium medium) {
    vec3 T, L;
    waterSegment(pos, dir, dist, 0.0, medium, T, L);
    return color * T + L;
}

// At a submerged interface, only the ray transmitted into air can see the sky.
vec3 waterBoundaryRay(vec3 pos, vec3 side, vec3 dir, bool submergedRay, bool useVoxels, ivec2 px, WaterMedium medium) {
    vec3 start = pos + 0.04 * side;
    vec3 view = (gbufferModelView * vec4(start, 1.0)).xyz;
    vec3 screenCol = vec3(0.0);
    float weight = 0.0, screenDist = 0.0;
    #if defined(SPECULAR_REFLECTIONS) && defined(SPECULAR_SSR)
        weight = traceTranslucentSSR(view, mat3(gbufferModelView) * dir, useVoxels, screenCol, screenDist);
    #else
        vec2 uv;
        if (waterBoundaryReceiver(view, dir, -side, 12.0, uv, screenDist)) {
            screenCol = texelFetch(colortex0, ivec2(uv * screenSize()), 0).rgb;
            weight = 1.0;
        }
    #endif
    if (submergedRay && weight > 0.0) screenCol = immersedRayColor(screenCol, pos, dir, screenDist, medium);
    if (weight >= 1.0) return screenCol;

    vec3 local = vec3(0.0), skyThroughput = vec3(1.0);
    float hitDist = deepWaterDistance;
    #ifdef SPECULAR_REFLECTIONS
        if (useVoxels && inVoxelBounds(ivec3(floor(worldToVoxelPos(start))))) {
            uint pose;
            local = traceVoxelReflection(start, dir, 0.018, px, 2 * VOXEL_RES_XZ + VOXEL_RES_Y, hitDist, pose, skyThroughput);
            if (hitDist <= 0.0 || hitDist >= 65504.0) hitDist = deepWaterDistance;
        }
    #endif
    if (submergedRay) local = immersedRayColor(local, pos, dir, hitDist, medium);
    else if (maxOf(skyThroughput) > 0.0) local += skyThroughput * waterReflectionSky(dir);
    return mix(local, screenCol, weight);
}

vec3 waterLookingOut(vec3 pos, vec3 view, vec3 eyeRay, vec3 normal, vec3 geoNormal, bool useVoxels, ivec2 px) {
    WaterMedium medium = cameraWaterMedium();
    float F = evalSnellInternalFresnel(saturate(dot(-eyeRay, normal)));
    // Total internal reflection leaves only the ray that stays in water.
    int rayCount = F < 1.0 ? 2 : 1;
    vec3 boundary = vec3(0.0);
    for (int i = min(frameCounter, 0); i < rayCount; ++i) {
        bool reflected = i == 0;
        vec3 dir = reflected ? reflect(eyeRay, normal) : refract(eyeRay, normal, WATER_IOR);
        vec3 side = reflected ? geoNormal : -geoNormal;
        vec3 color = waterBoundaryRay(pos, side, dir, reflected, useVoxels, px, medium);
        boundary = reflected ? color : mix(color, boundary, F);
    }

    vec3 T, L;
    vec3 eye = gbufferModelViewInverse[3].xyz;
    float depth = geoNormal.y < -0.5 ? max(pos.y - eye.y, 0.0) : 0.0;
    waterSegment(eye, eyeRay, length(view), depth, medium, T, L);
    return boundary * T + L;
}

vec3 waterLookingOut(vec3 pos, vec3 view, vec3 eyeRay, vec3 normal, vec3 geoNormal) {
    return waterLookingOut(pos, view, eyeRay, normal, geoNormal, false, ivec2(0));
}
#endif
