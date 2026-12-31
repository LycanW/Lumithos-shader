#ifndef LUMI_ATMOSPHERE_STORAGE_GLSL
#define LUMI_ATMOSPHERE_STORAGE_GLSL

// ---- Physical Atmosphere LUTs (Hillaire 2020: Transmittance, Multi-Scattering, Sky-View) ----
#ifdef STAGE_ATMO_TRANS_WRITE
    layout(rgba16f) uniform image2D atmoTransImg;
#else
    uniform sampler2D atmoTransTex;
#endif

#ifdef STAGE_ATMO_MULTI_WRITE
    layout(rgba16f) uniform image2D atmoMultiImg;
#else
    uniform sampler2D atmoMultiTex;
#endif

#ifdef STAGE_ATMO_SKY_WRITE
    layout(rgba16f) uniform writeonly image2D atmoSkyImg;
#else
    uniform sampler2D atmoSkyTex;
#endif

// ---- Volumetric cloud resources ----
#ifdef VOLUMETRIC_CLOUDS
const ivec2 CLOUD_SKY_RES = ivec2(128, 64);
#ifdef STAGE_NUBIS_WEATHER_WRITE
    layout(rg16f) uniform writeonly image2D colorimg11;
#elif defined(STAGE_CLOUD_NOISE_WRITE)
    layout(rgba8) uniform writeonly image2D colorimg11;
#else
    uniform sampler2D colortex11; // Periodic cloud atlas
#endif
#ifdef STAGE_CLOUD_SKY_WRITE
    layout(rgba16f) uniform writeonly image2D colorimg10;
#else
    uniform sampler2D colortex10; // 128x64 cloud reflection dome
#endif
#if CLOUD_MODE == 1
    #ifdef STAGE_CLOUD_LIGHT_WRITE
        layout(rgba16f) uniform writeonly image2D colorimg12;
    #else
        uniform sampler2D colortex12;
    #endif
#endif
#endif

#endif
