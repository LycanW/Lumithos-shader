
// Pass: Hillaire 2020 Transmittance LUT (256 x 64)
// Integrates spectral optical depth through Rayleigh + Mie + 25km Ozone atmosphere.
#define STAGE_ATMO_TRANS_WRITE
#include "/program/IrisBindings.glsl"
#include "/lib/environment/Atmosphere.glsl"

layout(local_size_x = 8, local_size_y = 8) in;
const ivec3 workGroups = ivec3(32, 8, 1); // exact 256 x 64

void main() {
    ivec2 px = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(px, ATMO_TRANS_RES))) return;

    float rainTag = rainStrength + 1.0;
    if (frameCounter > 1 && abs(imageLoad(atmoTransImg, px).a - rainTag) < 1.5e-3) return;

    vec2 uv = (vec2(px) + 0.5) / vec2(ATMO_TRANS_RES);
    float r, mu;
    atmoTransUVToParams(uv, r, mu);

    float distTop = atmoRaySphereDist(r, mu, ATMO_TOP_R);
    if (distTop <= 0.0) {
        imageStore(atmoTransImg, px, vec4(1.0, 1.0, 1.0, rainTag));
        return;
    }

    const int STEPS = 40;
    float start = 0.0;
    vec3 opticalDepth = vec3(0.0);

    for (int i = 0; i < STEPS; ++i) {
        // Near-surface droplets and aerosols occupy only a small part of a
        // vertical chord. Integrate the true widths of the quadratic cells.
        float u = float(i + 1) / float(STEPS);
        float end = distTop * (u * u);
        float dt = end - start;
        float t = (start + end) * 0.5;
        start = end;
        float ri = sqrt(max(r * r + t * t + 2.0 * r * t * mu, ATMO_BOTTOM_R * ATMO_BOTTOM_R));
        vec3 sR, sM, ext;
        atmoSampleMedium(ri - ATMO_BOTTOM_R, rainStrength, sR, sM, ext);
        opticalDepth += ext * dt;
    }

    vec3 trans = exp(-opticalDepth);
    imageStore(atmoTransImg, px, vec4(trans, rainTag));
}
