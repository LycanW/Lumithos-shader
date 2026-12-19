// Voxy translucent LOD fragment patch: stages nearest translucent attributes in colortex6/7.
// Shaded after deferred lighting and Hi-Z pyramid generation in deferred20 (full WaterSurface + SSR).
layout(location = 0) out vec4 translucentData0;
layout(location = 1) out vec4 translucentData1;

void voxy_emitFragment(VoxyFragmentParameters parameters) {
    bool isWater = parameters.customId == 10001u;
    vec3 surfaceColor = isWater
        ? clamp(parameters.tinting.rgb, 0.0, 1.0)
        : clamp(parameters.sampledColour.rgb * parameters.tinting.rgb, 0.0, 1.0);
    float coverage = isWater ? 1.0 : max(clamp(parameters.sampledColour.a, 0.0, 1.0), 1.0 / 1024.0);
    vec2 lm = clamp((parameters.lightMap * 256.0 - 8.0) * (1.0 / 232.0), 0.0, 1.0);
    translucentData0 = vec4(surfaceColor, coverage);
    translucentData1 = vec4(lm, float(parameters.face & 7u) * (1.0 / 7.0), isWater ? 1.0 : 0.0);
}
