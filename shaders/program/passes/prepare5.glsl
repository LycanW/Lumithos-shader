
#include "/fx/lib/Atmosphere.glsl"
#include "/lib/Raytrace.glsl"

layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(1, 1, 1);

uniform ivec2 eyeBrightness;
layout(rgba16f) uniform writeonly image2D handSkyIrradianceImg;

shared vec3 skyDirections[64];
shared vec3 skyRadiance[64];
shared vec3 openSky[64];

void main() {
    uint index = gl_LocalInvocationIndex;

    // Fixed equal-area directions in the upper hemisphere. All hand pixels share
    // the same visibility estimate, independent of the viewmodel animation.
    float y = (float(index) + 0.5) / float(gl_WorkGroupSize.x);
    #ifndef LUMITHOS_OVERWORLD
        // The End has light below the islands too; there is no skylight lightmap
        // to gate this visibility-tested estimate in either alternate dimension.
        y = y * 2.0 - 1.0;
    #endif
    float azimuth = float(index) * 2.39996323;
    float radius = sqrt(1.0 - y * y);
    vec3 direction = vec3(radius * cos(azimuth), y, radius * sin(azimuth));
    skyDirections[index] = direction;
    openSky[index] = evalSky(direction, false);
    skyRadiance[index] = vec3(0.0);
    #ifdef DIFFUSE_PATH_TRACING
    #ifdef LUMITHOS_OVERWORLD
    if (eyeBrightness.y > 0)
    #endif
    {
        TraceHit hit = traceScene(vec3(0.0), direction, DIFFUSE_MAX_STEPS, 0.0, true);
        if (hit.exitedGrid) skyRadiance[index] = openSky[index] * hit.throughput;
    }
    #endif
    barrier();

    if (index < 6u) {
        vec3 axis = vec3(0.0);
        axis[index / 2u] = (index & 1u) == 0u ? 1.0 : -1.0;
        vec3 irradiance = vec3(0.0);
        vec3 openIrradiance = vec3(0.0);
        for (uint ray = 0u; ray < gl_WorkGroupSize.x; ++ray) {
            float cosine = max(dot(axis, skyDirections[ray]), 0.0);
            irradiance += skyRadiance[ray] * cosine;
            openIrradiance += openSky[ray] * cosine;
        }
        // 2*pi is the sampled solid angle. Lambertian normalization divides by pi.
        float scale = 2.0 / float(gl_WorkGroupSize.x);
        #ifndef LUMITHOS_OVERWORLD
            scale *= 2.0; // full sphere, rather than 2*pi upper hemisphere
        #endif
        imageStore(handSkyIrradianceImg, ivec2(index, 0), vec4(irradiance * scale, 0.0));
        imageStore(handSkyIrradianceImg, ivec2(index, 1), vec4(openIrradiance * scale, 0.0));
    }
}
