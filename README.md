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
  · <a href="#highlights">Highlights</a>
  · <a href="#installation">Install</a>
  · <a href="#requirements">Requirements</a>
  · <a href="#performance-reference">Performance</a>
  · <a href="#make-it-yours">Settings</a>
  · <a href="#help--feedback">Help</a>
</p>

> [!TIP]
> **Vulkan is recommended.** Lumithos has been confirmed to run successfully with a Vulkan-enabled build of Iris, with smoother performance than OpenGL in project testing.

## Highlights

Lumithos focuses on how light moves through your builds: light spilling from glowing blocks, color bouncing onto nearby surfaces, and reflections that preserve more than just full-block shapes.

### Reflections beyond full cubes

Stairs, slabs, fences, and torches retain their model shapes in reflections, and nearby entities can appear too. Reflections combine screen-space information with traced scene geometry.

### Two different takes on volumetric clouds

Nubis-inspired low clouds can form broad bands or scattered groups, with controls for their shape, thickness, and erosion. The blocky alternative keeps Minecraft's chunky character, with rounded volumetric edges and soft vapor-like silhouettes.

### A procedural Milky Way

The Overworld night sky has a surrounding galactic band, a warmer central bulge, dark dust patches, and dense star populations. It is generated in shader code rather than painted onto a skybox, and rotates with world time.

### End nebulae that erupt along their own fissures

Purple-blue clouds and dark dust form one connected celestial structure. During an End flash, the existing fissure flares into a bright rupture with a concentrated burst core.

### Block relief that keeps the pixels

With a height-map resource pack, opaque terrain gains pixel-defined recesses and side walls through parallax. Looking across a surface reveals depth rather than only the lighting changes of a normal map.

<details>
<summary>More supported features</summary>

| Area | Features |
| --- | --- |
| **Lighting** | Colored indirect light, sampled block lights, and tinted light transmission through stained glass. |
| **Water** | Animated waves, wave parallax, refraction, and chromatic underwater caustics. |
| **Materials** | LabPBR 1.3 metals, roughness, normal maps, emission, and rain wetness. |
| **Image quality** | Temporal denoising, FSR 3.1 anti-aliasing and upscaling, RCAS sharpening, and bloom. |
| **Camera** | Multi-zone and spot metering, auto exposure and white balance, optional viewfinder histogram, and four tone-mapping options. |

</details>

**A PBR resource pack is optional.** Default Minecraft textures work; a LabPBR pack supplies the extra maps for detailed material effects.

## Requirements

| | What you need |
| --- | --- |
| **Game** | Minecraft: Java Edition. |
| **Recommended setup** | **Iris with Vulkan support**, with the renderer and dependencies required by that build. Use versions matching your Minecraft installation and enable the Vulkan backend. |
| **OpenGL alternative** | Standard [Iris](https://irisshaders.dev/) + [Sodium](https://modrinth.com/mod/sodium), with versions matching your Minecraft installation. **OptiFine is not supported.** |
| **Graphics** | Tested on mainstream **NVIDIA, AMD, and Intel** GPUs. Up-to-date graphics drivers are recommended. |
| **Resource pack** | None required. Use a **LabPBR 1.3** resource pack for authored PBR materials and block relief. |

> [!NOTE]
> The download above follows the current development code on `main`, not a pinned release.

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

## Implementation notes

<details>
<summary>How the highlights are built</summary>

A few implementation choices behind the visuals:

- **Two geometry tracks**: full cubes use compact six-face descriptors; non-cube models use triangle records, preserving shapes that a cube-only scene would lose. Terrain is captured in the shadow vertex stage, while entities use triangle capture. A **16³ → 4³ → 1³** hierarchy skips empty space during tracing.
  - Terrain capture: [`TerrainShadowVertex.glsl`](shaders/program/TerrainShadowVertex.glsl), [`SceneVoxelization.glsl`](shaders/lib/SceneVoxelization.glsl).
  - Geometry and tracing: [`SceneGeo.glsl`](shaders/lib/SceneGeo.glsl), [`Raytrace.glsl`](shaders/lib/Raytrace.glsl). Entity capture uses [`ShadowGeometry.glsl`](shaders/program/ShadowGeometry.glsl).
- **Lighting cached on surfaces**: a world-space hash cache stores RGB irradiance by surface location and orientation instead of placing its cache samples in empty space. Updates trace from observed hit points and normals; four LODs and coarser-level blending reuse lighting at different distances. The cache also supplies vMF path guiding.
  - [`RadianceCache.glsl`](shaders/lib/RadianceCache.glsl), [`prepare3.glsl`](shaders/program/passes/prepare3.glsl), [`SurfaceCachePublish.glsl`](shaders/lib/SurfaceCachePublish.glsl).
- **Cloud shapes, not just cloud presets**: low clouds use authored vertical density profiles, cloud-group structure, and erosion; the blocky mode uses a three-dimensional rounded signed-distance shape with volumetric edge softening. Low-cloud radiance and transmittance are reused through view-direction cache tiles.
  - [`NubisLowClouds.glsl`](shaders/lib/NubisLowClouds.glsl), [`Clouds.glsl`](shaders/lib/Clouds.glsl), [`ScreenCloudTiles.glsl`](shaders/lib/ScreenCloudTiles.glsl). Low-cloud authoring preset: [`cloud-preset.json`](cloud-preset.json).
- **Per-texel relief intersections**: the height-map trace walks texels in ray order and tests both their flat tops and vertical walls. Sampling wraps inside the current atlas tile, and relief fades with the texture's screen footprint.
  - [`BlockParallax.glsl`](shaders/lib/BlockParallax.glsl), [`GBufferOpaque.glsl`](shaders/program/GBufferOpaque.glsl).
- **Procedural Milky Way**: the Overworld galaxy combines a surrounding stellar disk, a brighter central bulge, noise-shaped dust extinction, and dense point-star populations rather than a skybox texture. The starfield rotates with world time and responds to twilight, weather, and atmospheric transmittance.
  - [`Atmosphere.glsl`](shaders/lib/Atmosphere.glsl): `evalStarfield()`, `galacticStars()`, and the galactic-band construction.
- **End nebula & flash bursts**: glowing clouds, dark dust, and the central fissure share one continuous three-dimensional density structure rather than independent sky patterns. End flashes erupt along the existing fissure with a localized bright core. Procedural point stars account for their pixel footprint to reduce subpixel shimmer.
  - [`DimensionEnvironment.glsl`](shaders/lib/DimensionEnvironment.glsl): `endRiftCoordinate()`, `endBurstCenter()`, and `evalEndEnvironment()`.

</details>

## License & acknowledgments

This project is licensed under the [GNU General Public License v3.0](LICENSE).

References and third-party resources include [AMD FidelityFX FSR](https://github.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK) (MIT) and [Christoph Peters' free blue-noise textures](https://momentsingraphics.de/BlueNoise.html) (CC0).
