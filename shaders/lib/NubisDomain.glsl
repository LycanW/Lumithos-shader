#ifndef LIB_NUBIS_DOMAIN_GLSL
#define LIB_NUBIS_DOMAIN_GLSL

#include "/lib/NubisLowPreset.glsl"

const mat2 nubisQuarterTurn = mat2(0.0, 1.0, -1.0, 0.0);
const mat2 nubisFootprintBasis = mat2(0.84, 0.54, -0.54, 0.84) / nubisFootprintScale;
const float nubisWeatherRatio = nubisWeatherScale / 21000.0;
const float nubisBodyFineScale = nubisBodyScale * (265.0 / 1050.0);
const int nubisWeatherWarpXGrid = 0, nubisWeatherWarpZGrid = 1, nubisRegionalCoverageGrid = 2, nubisWeatherTypeGrid = 3;
const int nubisFootprintWarpXGrid = 4, nubisFootprintWarpZGrid = 5;
const int nubisFootprintMainGrid = 6, nubisFootprintFineGrid = 7, nubisFootprintCellsGrid = 8;
const int nubisBodyMainGrid = 9, nubisBodyMidGrid = 10, nubisBodyFineGrid = 11;
const int nubisErosionMainGrid = 12, nubisErosionFineGrid = 13;
const mat2 nubisBasis[14] = mat2[](
    mat2(1.0) / (18000.0 * nubisWeatherRatio), -nubisQuarterTurn / (18000.0 * nubisWeatherRatio),
    mat2(1.0) / nubisWeatherScale, mat2(1.0) / (10000.0 * nubisWeatherRatio),
    0.54 * nubisFootprintBasis, 0.54 * nubisQuarterTurn * nubisFootprintBasis,
    nubisFootprintBasis, -1.83 * nubisQuarterTurn * nubisFootprintBasis,
    mat2(0.91, 0.0, 0.0, 1.06) * nubisFootprintBasis,
    mat2(1.0) / nubisBodyScale, -nubisQuarterTurn / (nubisBodyScale * (530.0 / 1050.0)),
    mat2(0.70, 0.71, -0.71, 0.70) / nubisBodyFineScale,
    mat2(1.0) / nubisDetailScale, nubisQuarterTurn / (nubisDetailScale * (70.0 / 155.0))
);

struct NubisGridOrigin {
    ivec2 cell;
    vec2 fraction;
};
const int cloudUpdatePeriod = 64;
const int cloudFrames = cloudUpdatePeriod + 1;

struct NubisViewFrame {
    vec2 skyAngles; // Rendered sun and shadow-caster angles, in turns.
    int clockTransition;
    ivec4 cameraDay;
    vec4 fractionTime;
    ivec4 viewport; // Render width, height, frame index and last camera/clock cut.
};

#ifdef NUBIS_WRITE_DOMAIN
layout(std430, binding = 9) buffer NubisDomain {
#else
layout(std430, binding = 9) readonly buffer NubisDomain {
#endif
    uvec4 nubisDomeDispatch;
    NubisGridOrigin nubisOrigin[nubisBasis.length()];
    ivec2 nubisWeatherCenter, nubisWeatherShift;
    vec2 nubisWeatherFraction;
    int nubisWeatherValid, nubisDomeRefresh;
    NubisViewFrame nubisFrames[cloudFrames];
};
const ivec2 nubisDomeInterleave = ivec2(4, 2);
const int nubisWeatherSide = 1024;
const int nubisCellsPerRegion = 64;
const float nubisWeatherSpacing = nubisWeatherScale / float(nubisCellsPerRegion);

int nubisElapsedTicks(NubisViewFrame snapshot) {
    return worldTime - int(snapshot.fractionTime.w) + 24000 * clamp(worldDay - snapshot.cameraDay.w, -2, 2);
}

#ifdef NUBIS_WRITE_DOMAIN
// Multiply the fractional cell displacement in fixed point. The high word
// advances the hash cell; the low word retains the sub-cell position.
void nubisShiftOrigin(inout NubisGridOrigin origin, int count, vec2 displacement) {
    ivec2 whole = ivec2(displacement);
    vec2 remainder = displacement - vec2(whole);
    uvec2 high, low;
    uint magnitude = count < 0 ? 0u - uint(count) : uint(count);
    umulExtended(uvec2(magnitude), uvec2(abs(remainder) * 4294967296.0), high, low);
    ivec2 direction = ivec2(sign(remainder)) * (count < 0 ? -1 : 1);
    origin.cell += whole * count + direction * ivec2(high);
    origin.fraction += vec2(direction) * vec2(low) * (1.0 / 4294967296.0);
}

void nubisWriteOrigin(int layer) {
    mat2 basis = nubisBasis[layer];
    vec2 velocity = nubisWindVelocity;
    if (layer >= nubisBodyMainGrid) velocity += vec2(0.8, -0.4);
    if (layer >= nubisErosionMainGrid) velocity += vec2(-0.35, 1.35);
    vec2 dailyDrift = basis * (-1200.0 * velocity);
    NubisGridOrigin origin = NubisGridOrigin(ivec2(0),
        basis * cameraPositionFract.xz + dailyDrift * (float(worldTime) / 24000.0));
    nubisShiftOrigin(origin, cameraPositionInt.x, basis[0]);
    nubisShiftOrigin(origin, cameraPositionInt.z, basis[1]);
    nubisShiftOrigin(origin, worldDay, dailyDrift);
    origin.cell += ivec2(floor(origin.fraction));
    origin.fraction = fract(origin.fraction);
    nubisOrigin[layer] = origin;
    if (layer == nubisRegionalCoverageGrid) {
        vec2 subcell = origin.fraction * float(nubisCellsPerRegion);
        ivec2 center = origin.cell * nubisCellsPerRegion + ivec2(floor(subcell));
        int previousSlot = (frameCounter % cloudFrames + cloudFrames - 1) % cloudFrames;
        bool resident = nubisWeatherValid != 0 && all(equal(nubisFrames[previousSlot].viewport.xy, renderRes()));
        nubisWeatherShift = resident ? center - nubisWeatherCenter : ivec2(nubisWeatherSide, 0);
        nubisWeatherValid = 1;
        nubisWeatherCenter = center;
        nubisWeatherFraction = fract(subcell);
    }
}
#else
vec2 nubisLocalGrid(int layer, vec2 position) {
    return nubisBasis[layer] * position + nubisOrigin[layer].fraction;
}
#endif

#endif
