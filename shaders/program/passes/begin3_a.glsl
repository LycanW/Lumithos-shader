
#define STAGE_NUBIS_WEATHER_WRITE
#include "/program/IrisBindings.glsl"
#include "/lib/environment/Atmosphere.glsl"
#if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1
#include "/lib/environment/NubisLowClouds.glsl"
#endif

layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(256, 1, 1);

void main() {
    #if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1
    if (gl_GlobalInvocationID.x == 0u)
        lumiFrame.cloudAmbient = vec4(diffuseAtmosphere(vec3(0.0, 1.0, 0.0)), 0.0);
    // The weather field advects rigidly. Only newly exposed columns and rows need filling.
    const int side = nubisWeatherSide;
    ivec2 delta = clamp(nubisWeatherShift, ivec2(-side), ivec2(side));
    ivec2 width = abs(delta);
    int columns = width.x * side;
    int count = columns + (side - width.x) * width.y;
    for (int i = int(gl_GlobalInvocationID.x); i < count; i += int(gl_NumWorkGroups.x * gl_WorkGroupSize.x)) {
        ivec2 at;
        if (i < columns) {
            at = ivec2(i / side, i % side);
            if (delta.x > 0) at.x += side - width.x;
        } else {
            int k = i - columns;
            at = ivec2(k % (side - width.x), k / (side - width.x));
            if (delta.x < 0) at.x += width.x;
            if (delta.y > 0) at.y += side - width.y;
        }
        ivec2 offset = at - side / 2;
        ivec2 slot = (nubisWeatherCenter + offset) & (side - 1);
        vec2 xz = (vec2(offset) - nubisWeatherFraction) * nubisWeatherSpacing;
        vec4 value = vec4(nubisWeatherAt(xz), 0.0, 1.0);
        imageStore(colorimg11, slot, value);
        if (slot.x == 0) imageStore(colorimg11, ivec2(side, slot.y), value);
        if (slot.y == 0) imageStore(colorimg11, ivec2(slot.x, side), value);
        if (all(equal(slot, ivec2(0)))) imageStore(colorimg11, ivec2(side), value);
    }
    #endif
}
