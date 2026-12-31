<h1 align="center">Lumithos</h1>

<p align="center">
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <em>Lumi Mythos</em><br>
  A real-time hybrid path-tracing shader pack for Minecraft: Java Edition.<br>
  <strong>Colored bounce lighting · Detailed reflections · Volumetric skies</strong>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/backend-Vulkan_recommended-b44957?style=flat-square" alt="Vulkan recommended">
  <img src="https://img.shields.io/badge/loader-Iris-7256cf?style=flat-square" alt="Requires Iris">
  <img src="https://img.shields.io/badge/materials-LabPBR_1.3-25877c?style=flat-square" alt="LabPBR 1.3 material support">
  <img src="https://img.shields.io/badge/core-Lumi--FX-3b82f6?style=flat-square" alt="Built on Lumi-FX">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-blue?style=flat-square" alt="License: GPL v3.0"></a>
</p>

<p align="center">
  <a href="#highlights">Highlights</a>
  · <a href="#installation">Install</a>
  · <a href="#requirements">Requirements</a>
  · <a href="#performance-reference">Performance</a>
  · <a href="#make-it-yours">Settings</a>
  · <a href="#help--feedback">Help</a>
</p>

> [!TIP]
> **Vulkan is recommended.** Lumithos has been confirmed to run successfully with a Vulkan-enabled build of Iris, with smoother performance than OpenGL in project testing.

## Highlights

Lumithos focuses on how light moves through your builds: light spilling from glowing blocks, color bouncing onto nearby surfaces, and reflections that preserve more than just full-block shapes. It shares its atmosphere, water, cloud, material, and post-processing core with its lighter sister pack [**Luminuet**](https://github.com/LycanW/Luminuet-shader) via the [`Lumi-FX`](https://github.com/LycanW/Lumi-FX) core.

### Reflections beyond full cubes

Stairs, slabs, fences, and torches retain their model shapes in reflections, and nearby entities can appear too. Opaque surfaces trace reflections through the voxel scene. Water and glass can also use the current frame’s depth pyramid for screen-space reflections.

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
| **Atmosphere** | Physical aerial perspective, diurnal valley fog, volumetric godrays, and adjustable sun path rotation. |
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
> This pack includes [Lumi-FX](https://github.com/LycanW/Lumi-FX) as source under `shaders/lib/` and `shaders/program/`, with assets and the license in `shaders/fx/`. For a GitHub ZIP, extract the archive and place the folder containing `shaders/` directly in `shaderpacks/`.

## Performance reference

Reference setup and performance during everyday gameplay:

| | Reference setup |
| --- | --- |
| **CPU** | AMD Ryzen 9 7900X |
| **GPU** | Intel Arc A770 |
| **System memory** | 32 GB |
| **Resolution** | 1920 × 1080, native resolution |
| **Shader settings** | Earlier defaults with 1/4 diffuse tracing, checkerboarded rough reflections and no upscaling |
| **Observed performance** | Approximately **60 FPS** in typical gameplay scenes |

## Installation

1. **Recommended: Vulkan.** Install a Vulkan-enabled Iris build for your Minecraft version, follow that build's renderer/dependency instructions, and enable the Vulkan backend.
   - **OpenGL alternative**: install standard **Iris + Sodium** for your Minecraft version and launch that game profile.
2. To install with Git, run the following command in your game instance’s `shaderpacks/` folder.
   ```bash
   git clone https://github.com/LycanW/Lumithos-shader.git Lumithos
   ```
3. In Minecraft, open **Options → Video Settings → Shader Packs**, select **Lumithos**, and apply it.
4. Start with the default settings. Open **Shader Pack Settings** to adjust the options below.

**Not appearing in the list?** Make sure the folder directly inside `shaderpacks/` contains `shaders/` (including `lib/`, `program/` and `fx/`). Avoid an extra nested folder between the pack folder and `shaders/`.

## Make it yours

These are in-game settings—you do not need to edit shader files. Menu names below match the English UI.

| I want to… | Where to look | Start here |
| --- | --- | --- |
| **Get more FPS** | Color & Post-Processing → FSR 3.1 / Upscaling & AA | Keep **FSR Temporal AA / Upscaling** on and try **FSR Render Scale: 67% (Quality)**. Lower scales trade fine detail for less per-pixel rendering work. |
| **Reduce diffuse tracing cost** | Path Tracing | Lower **Diffuse Tracing Resolution** from **1/1 (Full-Res)** to **1/2** or **1/4**. Newly visible surfaces receive fewer samples. |
| **Keep reflection cost down** | Path Tracing | Lower **Reflection Bounces** from **3** to **1**. For further savings, enable **Half-Res Rough Specular Checkerboard** or disable **Entity Reflections** if you do not need reflected mobs and players. |
| **Change the sky** | Sky & Atmosphere | Switch **Cloud Type** between Nubis low clouds and Blocky. Tune each style in its submenu. **Cloud Shadows** are optional and off by default. |
| **Add texture relief** | Materials | Enable **Block Relief (LabPBR)** with a height-map resource pack. Adjust **Maximum Relief Depth** to taste. |
| **Adjust brightness or color** | Color & Post-Processing → Camera | Use **Exposure & Metering** for brightness and **White Balance** for color. Disable Auto White Balance to set temperature and tint manually. |

Lumithos defaults to **full-resolution diffuse and specular tracing**, up to **3 specular bounces** and native-resolution FSR anti-aliasing. Upscaling and rough specular checkerboarding are off by default.

## Help & feedback

### Do I need an RTX card? Does FSR generate frames?

No to both. Ray tracing runs in shader code rather than requiring RTX hardware. The FSR integration provides **temporal anti-aliasing and upscaling**, not frame generation. Your GPU and driver still need to meet the requirements above.

### Why don't my blocks look shiny or bumpy?

The default textures do not provide the extra material maps. Add a **LabPBR 1.3** resource pack for authored metal, gloss, normal, and height detail. Block Relief also needs to be enabled for the height effect.

### Why can lighting or reflections change as I move?

Ray-traced effects use a **finite scene around the camera**, not the entire loaded world. Increasing Minecraft's render distance does not enlarge that traced scene. Temporal filtering and cached lighting also need time to settle after movement or lighting changes; some noise, delayed updates, or ghosting may still occur.

### The pack fails to load, or something looks wrong

Update your graphics driver, check the requirements for your chosen backend, and verify that the `shaders/lib/`, `shaders/program/` and `shaders/fx/` folders are complete. Test with the default shader settings without a resource pack and only your Iris build and its required renderer/dependencies; for the standard OpenGL path, that means Iris + Sodium. If a problem occurs only on Vulkan, comparing it with OpenGL can help isolate the cause.

[Open an issue](https://github.com/LycanW/Lumithos-shader/issues) and include:

- Minecraft version, exact Iris build/fork, **Vulkan or OpenGL backend**, and renderer/dependency versions; the shader commit or download date.
- GPU model, driver version, and operating system.
- Relevant shader settings, resource packs, and mods.
- A screenshot or short video, reproduction steps, and the relevant error from `logs/latest.log` in your game instance. Remove personal information before sharing logs.

## Implementation notes

<details>
<summary>How the highlights are built</summary>

A few implementation choices behind the visuals:

- **Two geometry tracks**: full cubes use compact six-face descriptors; non-cube models use triangle records, preserving shapes that a cube-only scene would lose. Terrain is captured in the shadow vertex stage without a geometry shader, while entities use triangle capture. A **16³ → 4³ → 1³** hierarchy skips empty space during tracing.
  - Terrain capture: [`shadow_solid_vertex.glsl`](shaders/program/passes/shadow_solid_vertex.glsl), [`SceneVoxelization.glsl`](shaders/lib/scene/SceneVoxelization.glsl).
  - Geometry and tracing: [`SceneGeo.glsl`](shaders/lib/scene/SceneGeo.glsl), [`Raytrace.glsl`](shaders/lib/trace/Raytrace.glsl). Entity capture uses [`ShadowGeometry.glsl`](shaders/lib/scene/ShadowGeometry.glsl).
- **Lighting cached on surfaces**. A world-space hash table stores RGB irradiance by surface location and orientation at four levels of detail. Each frame gathers new samples separately. The next frame publishes them before tracing begins.
  - [`RadianceCache.glsl`](shaders/lib/cache/RadianceCache.glsl), [`composite.glsl`](shaders/program/passes/composite.glsl), [`prepare4.glsl`](shaders/program/passes/prepare4.glsl).
- **Shared `Lumi-FX` visual core**: clouds, atmosphere, Milky Way, End nebulae, block relief, water optics, FSR 3.1 TAAU, and camera metering use the [`Lumi-FX`](https://github.com/LycanW/Lumi-FX) sources bundled in `shaders/lib/` and `shaders/program/`:
  - **Volumetric clouds**: [`NubisLowClouds.glsl`](shaders/lib/environment/NubisLowClouds.glsl), [`Clouds.glsl`](shaders/lib/environment/Clouds.glsl), [`ScreenCloudTiles.glsl`](shaders/lib/environment/ScreenCloudTiles.glsl).
  - **Per-texel relief intersections**: [`BlockParallax.glsl`](shaders/lib/surface/BlockParallax.glsl), [`GBufferOpaque.glsl`](shaders/lib/surface/GBufferOpaque.glsl).
  - **Procedural Milky Way**: [`Atmosphere.glsl`](shaders/lib/environment/Atmosphere.glsl) (`evalStarfield()`, `galacticStars()`).
  - **End nebula & flash bursts**: [`DimensionEnvironment.glsl`](shaders/lib/environment/DimensionEnvironment.glsl) (`endRiftCoordinate()`, `endBurstCenter()`, `evalEndEnvironment()`).

</details>

## License & acknowledgments

This project is licensed under the [GNU General Public License v3.0](LICENSE).

References and third-party resources include [AMD FidelityFX FSR](https://github.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK) (MIT) and [Christoph Peters' free blue-noise textures](https://momentsingraphics.de/BlueNoise.html) (CC0).
