<h1 align="center">Lumithos</h1>

<p align="center">
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  A real-time hybrid path-tracing shader pack for Minecraft: Java Edition.<br>
  <strong>Colored bounce lighting · Detailed reflections · Volumetric skies</strong>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/backend-Vulkan_recommended-b44957?style=flat-square" alt="Vulkan recommended">
  <img src="https://img.shields.io/badge/loader-Iris-7256cf?style=flat-square" alt="Requires Iris">
  <img src="https://img.shields.io/badge/materials-LabPBR_1.3-25877c?style=flat-square" alt="LabPBR 1.3 material support">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-blue?style=flat-square" alt="License: GPL v3.0"></a>
</p>

<p align="center">
  <a href="https://github.com/LycanW/Lumithos-shader/archive/refs/heads/main.zip"><strong>Download development ZIP</strong></a>
  · <a href="#installation">Install</a>
  · <a href="#requirements">Requirements</a>
  · <a href="#performance-reference">Performance</a>
  · <a href="#make-it-yours">Settings</a>
  · <a href="#help--feedback">Help</a>
</p>

> [!TIP]
> **Vulkan is recommended.** Lumithos has been confirmed to run successfully with a Vulkan-enabled build of Iris, with smoother performance than OpenGL in project testing. Results still depend on your hardware, drivers, and settings.

## What you'll see

Lumithos focuses on how light moves through your builds: light spilling from glowing blocks, color bouncing onto nearby surfaces, and reflections that preserve more than just full-block shapes.

| Feature | In your world |
| --- | --- |
| **Bounced & colored lighting** | Indirect light and sampled block lights bring color into interiors and shaded corners. |
| **Reflections beyond cubes** | Stairs, slabs, fences, torches, and other captured geometry retain their shapes in reflections. Nearby entities can appear in reflections too. |
| **Volumetric skies** | Choose billowing Nubis-inspired low clouds or a blocky cloud style, with reflections and optional cloud shadows. Atmospheric haze adds depth to distant scenery. |
| **Water & translucency** | Animated waves, refraction, underwater light patterns, and colored light passing through stained glass. |
| **Detailed materials** | LabPBR 1.3 support adds authored metals, roughness, normal maps, emission, and height-map relief on opaque terrain. |
| **Image & camera controls** | FSR 3.1 anti-aliasing and upscaling, adjustable sharpening, bloom, auto exposure, white balance, and four tone-mapping options. |

**A PBR resource pack is optional.** Default Minecraft textures work; a LabPBR pack supplies the extra maps for detailed material effects.

## Requirements

| | What you need |
| --- | --- |
| **Game** | Minecraft: Java Edition. |
| **Recommended setup** | **Iris with Vulkan support**, with the renderer and dependencies required by that build. Use versions matching your Minecraft installation and enable the Vulkan backend. |
| **OpenGL alternative** | Standard [Iris](https://irisshaders.dev/) + [Sodium](https://modrinth.com/mod/sodium), with versions matching your Minecraft installation. **OptiFine is not supported.** |
| **Graphics** | Tested on mainstream **NVIDIA, AMD, and Intel** GPUs. Up-to-date graphics drivers are recommended. |
| **Resource pack** | None required. Use a **LabPBR 1.3** resource pack for authored PBR materials and block relief. |

> [!IMPORTANT]
> This is a developing shader pack. The download above follows the current `main` branch, not a pinned release. Successful testing does not guarantee compatibility with every GPU model, Iris build, or modpack.

## Performance reference

Reference setup and performance during everyday gameplay:

| | Reference setup |
| --- | --- |
| **CPU** | AMD Ryzen 9 7900X |
| **GPU** | Intel Arc A770 |
| **System memory** | 32 GB |
| **Resolution** | 1920 × 1080, native resolution |
| **Shader settings** | Default settings, no FSR upscaling |
| **Observed performance** | Approximately **60 FPS** in typical gameplay scenes |

## Installation

1. **Recommended: Vulkan.** Install a Vulkan-enabled Iris build for your Minecraft version, follow that build's renderer/dependency instructions, and enable the Vulkan backend.
   - **OpenGL alternative**: install standard **Iris + Sodium** for your Minecraft version and launch that game profile.
2. [Download Lumithos as a ZIP](https://github.com/LycanW/Lumithos-shader/archive/refs/heads/main.zip).
3. In Minecraft, open **Options → Video Settings → Shader Packs → Open Shader Pack Folder**.
4. Put the downloaded ZIP in that folder, select **Lumithos**, and apply it.
5. Start with the default settings. Open **Shader Pack Settings** to adjust the options below.

**Not appearing in the list?** Extract the ZIP and place the folder that directly contains `shaders/` inside your instance's `shaderpacks/` folder. Avoid an extra nested folder between the pack folder and `shaders/`.

## Make it yours

These are in-game settings—you do not need to edit shader files. Menu names below match the English UI.

| I want to… | Where to look | Start here |
| --- | --- | --- |
| **Get more FPS** | Color & Post-Processing → FSR 3.1 / Upscaling & AA | Keep **FSR Temporal AA / Upscaling** on and try **FSR Render Scale: 67% (Quality)**. Lower scales trade fine detail for less per-pixel rendering work. |
| **Reduce lighting noise** | Path Tracing | Raise **Diffuse Tracing Resolution** from **1/4** to **1/2** or **Full-Res**. This costs more GPU time. |
| **Keep reflection cost down** | Path Tracing | Leave **Half-Res Rough Specular Checkerboard** on and **Reflection Bounces** at **1**. Try disabling **Entity Reflections** if you do not need reflected mobs and players. |
| **Change the sky** | Sky & Atmosphere | Switch **Cloud Type** between Nubis low clouds and Blocky. Tune each style in its submenu. **Cloud Shadows** are optional and off by default. |
| **Add texture relief** | Materials | Enable **Block Relief (LabPBR)** with a height-map resource pack. Adjust **Maximum Relief Depth** to taste. |
| **Adjust brightness or color** | Color & Post-Processing → Camera | Use **Exposure & Metering** for brightness and **White Balance** for color. Disable Auto White Balance to set temperature and tint manually. |

**Default starting point**: native-resolution FSR anti-aliasing, 1/4 diffuse tracing, checkerboarded rough reflections, and one reflection bounce. Upscaling is available, but is not enabled by default.

## Help & feedback

### Do I need an RTX card? Does FSR generate frames?

No to both. Ray tracing runs in shader code rather than requiring RTX hardware. The FSR integration provides **temporal anti-aliasing and upscaling**, not frame generation. Your GPU and driver still need to meet the requirements above.

### Why don't my blocks look shiny or bumpy?

The default textures do not provide the extra material maps. Add a **LabPBR 1.3** resource pack for authored metal, gloss, normal, and height detail. Block Relief also needs to be enabled for the height effect.

### Why can lighting or reflections change as I move?

Ray-traced effects use a **finite scene around the camera**, not the entire loaded world. Increasing Minecraft's render distance does not enlarge that traced scene. Temporal filtering and cached lighting also need time to settle after movement or lighting changes; some noise, delayed updates, or ghosting may still occur.

### The pack fails to load, or something looks wrong

Update your graphics driver, check the requirements for your chosen backend, and try the default shader settings without a resource pack. Test with only your Iris build and its required renderer/dependencies; for the standard OpenGL path, that means Iris + Sodium. If a problem occurs only on Vulkan, comparing it with OpenGL can help isolate the cause.

[Open an issue](https://github.com/LycanW/Lumithos-shader/issues) and include:

- Minecraft version, exact Iris build/fork, **Vulkan or OpenGL backend**, and renderer/dependency versions; the shader commit or download date.
- GPU model, driver version, and operating system.
- Relevant shader settings, resource packs, and mods.
- A screenshot or short video, reproduction steps, and the relevant error from `logs/latest.log` in your game instance. Remove personal information before sharing logs.

## Under the hood

<details>
<summary>For curious players and developers: rendering architecture & source map</summary>

Lumithos combines rasterization, voxel ray tracing, optional screen-space tracing, and temporal reconstruction. It is a hybrid renderer, not a claim that every effect is fully path traced.

- **Hybrid voxel scene**: a camera-centered **160 × 96 × 160** grid uses direct-addressed six-face descriptors for full cubes and compact triangle records for non-cube geometry. Traversal skips empty regions through a **16³ → 4³ → 1³** hierarchy.
  - Terrain capture: [`TerrainShadowVertex.glsl`](shaders/program/TerrainShadowVertex.glsl), [`SceneVoxelization.glsl`](shaders/lib/SceneVoxelization.glsl).
  - Geometry and tracing: [`SceneGeo.glsl`](shaders/lib/SceneGeo.glsl), [`Raytrace.glsl`](shaders/lib/Raytrace.glsl). Entity capture uses [`ShadowGeometry.glsl`](shaders/program/ShadowGeometry.glsl).
- **Surface radiance cache**: a four-way set-associative world-space hash cache stores RGB irradiance for directed surface patches at **0.5 / 1 / 2 / 4-block** LODs. Updates trace from observed surface hits, use separate publication passes, and supply vMF path guiding.
  - [`RadianceCache.glsl`](shaders/lib/RadianceCache.glsl), [`prepare3.csh`](shaders/prepare3.csh), [`SurfaceCachePublish.glsl`](shaders/lib/SurfaceCachePublish.glsl).
- **Denoising**: separate diffuse and rough-specular RELAX-style signals use fast/slow temporal means, history clipping, and five variance-guided à-trous passes. Deterministic mirror directions bypass rough-reflection filtering; eligible planar metal mirrors use virtual-depth motion reprojection.
  - [`LightFilter.glsl`](shaders/lib/LightFilter.glsl), [`LightSpatial.glsl`](shaders/program/LightSpatial.glsl), `deferred3.csh`–`deferred12.csh`.
- **Anti-aliasing & upscaling**: the **FSR 3.1.4-based** compute pipeline runs from `composite.csh` through `composite_e.csh`, including optional RCAS sharpening.
  - [`FSR3.glsl`](shaders/lib/FSR3.glsl), [`RenderScale.glsl`](shaders/lib/RenderScale.glsl).
- **Clouds & materials**: Nubis-inspired low clouds use a view-direction tile cache; blocky clouds offer an alternative style. LabPBR decoding and terrain relief are separate from the tracing representation.
  - [`Clouds.glsl`](shaders/lib/Clouds.glsl), [`ScreenCloudTiles.glsl`](shaders/lib/ScreenCloudTiles.glsl), [`GBufferOpaque.glsl`](shaders/program/GBufferOpaque.glsl), [`BlockParallax.glsl`](shaders/lib/BlockParallax.glsl).
  - [`cloud-preset.json`](cloud-preset.json) preserves the low-cloud authoring preset; it is not an in-game shader settings file.

</details>

## License & acknowledgments

This project is licensed under the [GNU General Public License v3.0](LICENSE).

References and third-party resources include [AMD FidelityFX FSR](https://github.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK) (MIT) and [Christoph Peters' free blue-noise textures](https://momentsingraphics.de/BlueNoise.html) (CC0).
