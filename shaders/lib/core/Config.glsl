#ifndef LIB_CONFIG_GLSL
#define LIB_CONFIG_GLSL

#include "/lib/core/Dimension.glsl"

// ---- Direct-Addressed Voxel Grid & 64-Way Occupancy Hierarchy ----
#define VOXEL_SCENE_ACTIVE
#define VOXEL_EMITTER_LIST
#define VOXEL_RES_XZ 160
#define VOXEL_RES_Y  96
#define BRICK_RES_XZ 40
#define BRICK_RES_Y  24
#define SUPER_RES_XZ 10
#define SUPER_RES_Y  6
#define TOTAL_VOXELS 2457600u

#include "/lib/core/VoxelTraceConfig.glsl"
#define MAX_SCENE_LIGHTS   4096u
#define LIGHT_CELL_SIZE    16
#define LIGHT_CELL_XZ      (VOXEL_RES_XZ / LIGHT_CELL_SIZE)
#define LIGHT_CELL_Y       (VOXEL_RES_Y / LIGHT_CELL_SIZE)
#define LIGHT_CELL_TOTAL   uint(LIGHT_CELL_XZ * LIGHT_CELL_XZ * LIGHT_CELL_Y)
#define LOCAL_LIGHT_MAX_REACH 16.0

// ---- World-Space 4-Way Set-Associative Surface Hash Cache (262,144 directed patches, 21 MiB + 16 B with update queue) ----
#define SC_NUM_BUCKETS      65536u
#define SC_BUCKET_SIZE      4u
#define SC_TOTAL_SLOTS      262144u
#define SC_STALE_FRAMES     24u
#define SC_WARMUP_SAMPLES   8u

// ---- Feature Toggles ----
#define DIFFUSE_PATH_TRACING
#define TRACK2_CUTOUT_BOUNDS
#define TRACK2_PACKET_BOUNDS
#define TRACK2_RAY_ORDER
// Diffuse tracing resolution: 0 = 1/4 (2x2 Bayer), 1 = 1/2 (Checkerboard), 2 = 1/1 (Full-Res)
#define DIFFUSE_TRACE_RES 2 // [0 1 2]
// 0 = 31-frame limit, 1 = 128-frame limit, 2 = frame-rate-scaled limits.
#define DIFFUSE_HISTORY_MODE 1 // [0 1 2]
//#define SPECULAR_CHECKERBOARD
// 0 = Bounded GGX VNDF, 2 = fitted core and spatially reused tail.
#define SPECULAR_LOBE_MODE 0 // [0 2]
#define SPECULAR_BOUNCES 3 // [1 2 3 4]
#define SPECULAR_SSR
#define PATH_GUIDING
#define SPECULAR_REFLECTIONS
#define ENTITY_REFLECTIONS
#define TAA_ENABLED
// FSR 3.1 TAAU render resolution scale (requires TAA_ENABLED):
// 0 = 100% (Native AA), 1 = 77% (Ultra Quality), 2 = 67% (Quality), 3 = 59% (Balanced), 4 = 50% (Performance)
#define RENDER_SCALE 0 // [0 1 2 3 4]
#define RCAS_ENABLED
#define RCAS_SHARPNESS 0.35 // [0.0 0.10 0.20 0.35 0.50 0.70 0.85 1.0]
#define BLOCK_PARALLAX
#define BLOCK_PARALLAX_DEPTH 0.25 // [0.05 0.10 0.15 0.20 0.25 0.30]

// Camera exposure controls. EXPOSURE is saved as a multiplier and displayed in stops.
#define AUTO_EXPOSURE
#define CAMERA_METERING_MODE 3 // [0 2 1 3]
//#define CAMERA_VIEWFINDER
#define EXPOSURE 1.0 // [0.0625 0.125 0.25 0.5 0.75 1.0 1.25 1.5 2.0 3.0 4.0 8.0 16.0 22.627417 32.0 64.0]
#define CAMERA_MIN_EV -4.0 // [-8.0 -7.0 -6.0 -5.0 -4.0 -3.0 -2.0 -1.0 0.0]
#define CAMERA_MAX_EV 4.5 // [0.0 1.0 2.0 3.0 3.5 4.0 4.5 5.0 5.5 6.0 7.0 8.0]
#define CAMERA_ADAPT_BRIGHT 0.45 // [0.15 0.25 0.35 0.45 0.6 0.8 1.0 1.5 2.0 3.0]
#define CAMERA_ADAPT_DARK 1.25 // [0.25 0.5 0.75 1.0 1.25 1.5 2.0 2.5 3.0 4.0]
#define CAMERA_AUTO_WHITE_BALANCE
#define CAMERA_COLOR_TEMPERATURE 6500 // [2000 2250 2500 2750 2850 3000 3200 3500 3800 4000 4500 5000 5200 5500 5750 6000 6250 6500 6750 7000 7250 7500 8000 8500 9000 9500 10000]
#define CAMERA_COLOR_TINT 0 // [-20 -15 -10 -8 -6 -4 -2 0 2 4 6 8 10 15 20]

// Tonemapper: 0 = AgX (Default), 1 = GT7, 2 = PBR Neutral, 3 = ACES
#define TONEMAP_MODE 0 // [0 1 2 3]
#define BLOOM_ENABLED
#define BLOOM_STRENGTH 0.06 // [0.02 0.04 0.06 0.08 0.12 0.16]
#define WATER_PARALLAX
#define WATER_CAUSTICS
#define WAVE_STRENGTH 1.0 // [0.25 0.5 0.75 1.0 1.25 1.5 2.0]
#define AERIAL_PERSPECTIVE
#define TERRAIN_FOG
#define FOG_DENSITY 1.0 // [0.25 0.5 0.75 1.0 1.5 2.0]
#define STAR_INTENSITY 1.0 // [0.0 0.5 1.0 1.5 2.0]
#define VOLUMETRIC_CLOUDS
#define CLOUD_MODE 1 // [0 1]
#define CLOUD_COVERAGE 0.45 // [0.20 0.30 0.40 0.45 0.55 0.65 0.80]
#define CLOUD_ALTITUDE 192.0 // [140.0 160.0 192.0 220.0 256.0 300.0]
//#define CLOUD_SHADOWS
#define DEBUG_VIEW 0 // [0 1 2 3 4 5 6]

// Iris stops reading the composite suffixes at the first disabled entry.
// Keep these resolve modes in sync with the contiguous slots in shaders.properties.
#if !defined(TAA_ENABLED) || DEBUG_VIEW == 1 || DEBUG_VIEW == 5 || DEBUG_VIEW == 6
    #define LUMI_SPATIAL_RESOLVE 1
#endif

#if defined(TAA_ENABLED) && DEBUG_VIEW == 0
    #ifdef RCAS_ENABLED
        #define RCAS_ACTIVE
    #endif
    // PrepareInputs keeps rawMasks.r zero; transparency and pose rejection use g/a.
    #define LUMI_FSR_ZERO_RAW_REACTIVE_MASK
    #if RENDER_SCALE == 0
        #define LUMI_FSR_NATIVE_AA
    #endif
#endif

// Keep the settings shared, but never run the Overworld cloud renderer in a
// dimension without its atmosphere. The shadow pass still captures geometry.
#ifndef LUMITHOS_OVERWORLD
    #undef TERRAIN_FOG
    #undef VOLUMETRIC_CLOUDS
    #undef CLOUD_SHADOWS
#endif

// ---- Lighting & Tracing Tuning ----
#define VOXEL_TRACE_MAX_STEPS 64 // Grid visits per ray segment, including the starting cell.
#define EMITTER_RANGE         40 // Source coverage for diffuse and specular hits in blocks. Zero disables the limit.
#define SC_MAX_ACCUM_NEAR     48.0
#define SC_MAX_ACCUM_MID      72.0
#define SC_MAX_ACCUM_FAR      96.0
#define EMISSIVE_SCALE        3.5
#define SPECULAR_ROUGH_CUTOFF 0.65

// ---- Shadow Map Constants ----
const int   shadowMapResolution = 2048; // [1024 2048 3072 4096]
const float shadowDistance      = 256.0; // [128.0 192.0 256.0 320.0]
const float voxelDistance       = 88.0; // Unculled 360-deg radius for 160x96x160 voxel grid (reversed culling)
const float shadowIntervalSize  = 2.0;
const float sunPathRotation     = -35.0; // [-90.0 -89.0 -88.0 -87.0 -86.0 -85.0 -84.0 -83.0 -82.0 -81.0 -80.0 -79.0 -78.0 -77.0 -76.0 -75.0 -74.0 -73.0 -72.0 -71.0 -70.0 -69.0 -68.0 -67.0 -66.0 -65.0 -64.0 -63.0 -62.0 -61.0 -60.0 -59.0 -58.0 -57.0 -56.0 -55.0 -54.0 -53.0 -52.0 -51.0 -50.0 -49.0 -48.0 -47.0 -46.0 -45.0 -44.0 -43.0 -42.0 -41.0 -40.0 -39.0 -38.0 -37.0 -36.0 -35.0 -34.0 -33.0 -32.0 -31.0 -30.0 -29.0 -28.0 -27.0 -26.0 -25.0 -24.0 -23.0 -22.0 -21.0 -20.0 -19.0 -18.0 -17.0 -16.0 -15.0 -14.0 -13.0 -12.0 -11.0 -10.0 -9.0 -8.0 -7.0 -6.0 -5.0 -4.0 -3.0 -2.0 -1.0 0.0 1.0 2.0 3.0 4.0 5.0 6.0 7.0 8.0 9.0 10.0 11.0 12.0 13.0 14.0 15.0 16.0 17.0 18.0 19.0 20.0 21.0 22.0 23.0 24.0 25.0 26.0 27.0 28.0 29.0 30.0 31.0 32.0 33.0 34.0 35.0 36.0 37.0 38.0 39.0 40.0 41.0 42.0 43.0 44.0 45.0 46.0 47.0 48.0 49.0 50.0 51.0 52.0 53.0 54.0 55.0 56.0 57.0 58.0 59.0 60.0 61.0 62.0 63.0 64.0 65.0 66.0 67.0 68.0 69.0 70.0 71.0 72.0 73.0 74.0 75.0 76.0 77.0 78.0 79.0 80.0 81.0 82.0 83.0 84.0 85.0 86.0 87.0 88.0 89.0 90.0]
const float ambientOcclusionLevel = 1.0;
#ifdef IRIS_FEATURE_SEPARATE_HARDWARE_SAMPLERS
    const bool shadowHardwareFiltering = true;
    const bool shadowtex0Nearest = false;
    const bool shadowtex1Nearest = false;
#else
    const bool shadowtex0Nearest = true;
    const bool shadowtex1Nearest = true;
#endif
const bool  shadowcolor0Nearest = true;

/*
    const int colortex0Format = RGBA16F;  // lit scene / final
    const int colortex1Format = RG32UI;   // G-Buffer 0: albedoRGB8+materialAO8, pbr+flags+sss
    const int colortex2Format = RG32UI;   // Packed normals; lightmap, vertex AO and grid face flag
    const int colortex3Format = RGBA16F;  // Diffuse GI, then LOD water radiance or native water distance
    const int colortex4Format = RGBA16F;  // Specular GI, then LOD water transmission (alpha retains mirror hit distance)
    const int colortex5Format = RGBA16F;  // Current local surface lighting and sky for translucent reflections
*/
#ifdef VOXY
/*
    const int colortex6Format = RGBA16F; // Voxy material staging, then red
    const int colortex7Format = RGBA16F; // Voxy material staging, then green
*/
#else
/*
    const int colortex6Format = RG16F;    // World red (L,T)
    const int colortex7Format = RG16F;    // World green (L,T)
*/
#endif
/*
    const int colortex8Format = RGBA16F;  // Split depth in RG, no-native-water flag in alpha
    const int colortex9Format = RGBA16F;  // Hand red (L,T) with coverage in B
    const int colortex10Format = RGBA16F; // 128x64 cloud reflection dome
*/
#if defined(VOLUMETRIC_CLOUDS) && CLOUD_MODE == 1
/*
    const int colortex11Format = RG16F;
*/
#else
/*
    const int colortex11Format = RGBA8;
*/
#endif
/*
    const int colortex12Format = RGBA16F; // Volumetric cloud shadow transmittance
    const int colortex13Format = RG16F;   // Hand green
    const int colortex14Format = RG16F;   // World blue
    const int colortex15Format = RG16F;   // Hand blue

    const bool colortex0Clear = true;
    const bool colortex1Clear = false;
    const bool colortex2Clear = false;
    const bool colortex3Clear = false;
    const bool colortex4Clear = false;
    const bool colortex5Clear = false;
    const bool colortex6Clear = true;
    const bool colortex7Clear = true;
    const bool colortex8Clear = true;
    const bool colortex9Clear = true;
    const bool colortex10Clear = false;
    const bool colortex11Clear = false;
    const bool colortex12Clear = false;
    const bool colortex13Clear = true;
    const bool colortex14Clear = true;
    const bool colortex15Clear = true;
    const vec4 colortex6ClearColor = vec4(0.0, 1.0, 0.0, 0.0);
    const vec4 colortex7ClearColor = vec4(0.0, 1.0, 0.0, 0.0);
    const vec4 colortex8ClearColor = vec4(0.0, 0.0, 0.0, 1.0);
    const vec4 colortex9ClearColor = vec4(0.0, 1.0, 0.0, 0.0);
    const vec4 colortex13ClearColor = vec4(0.0, 1.0, 0.0, 0.0);
    const vec4 colortex14ClearColor = vec4(0.0, 1.0, 0.0, 0.0);
    const vec4 colortex15ClearColor = vec4(0.0, 1.0, 0.0, 0.0);
*/

#endif
