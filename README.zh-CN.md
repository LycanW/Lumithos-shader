<h1 align="center">Lumithos</h1>

<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong>
</p>

<p align="center">
  为 Minecraft Java 版打造的实时混合路径追踪光影包。<br>
  <strong>彩色间接光照 · 精细几何反射 · 体积云与天空</strong>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/backend-Vulkan_recommended-b44957?style=flat-square" alt="优先推荐 Vulkan">
  <img src="https://img.shields.io/badge/loader-Iris-7256cf?style=flat-square" alt="需要 Iris">
  <img src="https://img.shields.io/badge/materials-LabPBR_1.3-25877c?style=flat-square" alt="支持 LabPBR 1.3 材质">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-blue?style=flat-square" alt="许可协议：GPL v3.0"></a>
</p>

<p align="center">
  <a href="https://github.com/LycanW/Lumithos-shader/archive/refs/heads/main.zip"><strong>下载开发版 ZIP</strong></a>
  · <a href="#安装方法">安装</a>
  · <a href="#运行要求">运行要求</a>
  · <a href="#性能参考">性能参考</a>
  · <a href="#按需调整">设置指南</a>
  · <a href="#常见问题与反馈">帮助</a>
</p>

> [!TIP]
> **优先推荐 Vulkan。** 项目实测已确认 Lumithos 能在支持 Vulkan 的 Iris 版本上成功运行，且相比 OpenGL 运行更流畅。具体表现仍取决于硬件、驱动和设置。

## 画面特色

Lumithos 关注光线如何照亮你的建筑：发光方块照亮周围空间，表面的颜色通过光线反弹影响邻近物体，而反射中的建筑也不再只有完整方块的轮廓。

| 特色 | 游戏中的效果 |
| --- | --- |
| **彩色光照与光线反弹** | 间接光照和方块光源采样，为室内与背光角落带来更丰富的色彩。 |
| **不止完整方块的反射** | 楼梯、台阶、栅栏、火把及其他被捕获的模型，在反射中保留实际形状。附近的实体也可以出现在反射中。 |
| **体积云与天空** | 可选择 Nubis 风格低云或方块云，支持云层反射和可选云影；大气雾让远景更有层次。 |
| **水体与半透明效果** | 动态水波、折射、水底光斑，以及穿过染色玻璃的彩色光线。 |
| **精细材质** | 支持 LabPBR 1.3 资源包中的金属、粗糙度、法线和自发光信息，并通过高度贴图表现不透明方块表面的凹凸。 |
| **画质与相机控制** | FSR 3.1 抗锯齿与超分辨率、可调锐化、辉光、自动曝光、白平衡，以及四种色调映射。 |

**PBR 资源包不是必需的。** 原版贴图也能使用；LabPBR 资源包提供额外贴图，用于表现更精细的材质效果。

## 运行要求

| 项目 | 要求 |
| --- | --- |
| **游戏** | Minecraft Java 版。 |
| **推荐配置** | **支持 Vulkan 的 Iris 版本**，以及该版本要求的渲染器与依赖。请使用与你的 Minecraft 版本匹配的版本，并启用 Vulkan 后端。 |
| **OpenGL 备选** | 标准版 [Iris](https://irisshaders.dev/) + [Sodium](https://modrinth.com/mod/sodium)，版本需与 Minecraft 匹配。**不支持 OptiFine**。 |
| **显卡支持** | 已在主流 **NVIDIA、AMD、Intel** 显卡上通过可用性测试，建议更新至较新的显卡驱动。 |
| **资源包** | 无强制要求。如需资源包制作的 PBR 材质和方块凹凸效果，请使用 **LabPBR 1.3** 资源包。 |

> [!IMPORTANT]
> 本光影仍在开发中。上方下载链接始终指向 `main` 分支的当前代码，并非固定的发布版本。实测可用不代表覆盖所有显卡型号、Iris 构建或整合包。

## 性能参考

日常游玩的测试配置与表现：

| 项目 | 参考配置与表现 |
| --- | --- |
| **CPU** | AMD Ryzen 9 7900X |
| **显卡** | Intel Arc A770 |
| **内存** | 32 GB |
| **分辨率** | 1920 × 1080，原生分辨率 |
| **光影设置** | 默认设置，不启用 FSR 超分辨率 |
| **运行表现** | 普通游玩场景约 **60 FPS** |

## 安装方法

1. **优先推荐 Vulkan**：安装与你的 Minecraft 版本匹配、支持 Vulkan 的 Iris 构建，按该构建的说明配置渲染器与依赖，并启用 Vulkan 后端。
   - **OpenGL 备选**：安装与你的 Minecraft 版本匹配的标准版 **Iris + Sodium**，然后启动对应的游戏实例。
2. [下载 Lumithos ZIP 压缩包](https://github.com/LycanW/Lumithos-shader/archive/refs/heads/main.zip)。
3. 在游戏中打开 **选项 → 视频设置 → 光影包 → 打开光影包文件夹**。
4. 将下载的 ZIP 放入该文件夹，选择 **Lumithos** 并应用。
5. 建议先使用默认设置。需要调整时，再打开**光影包设置**。

**列表里找不到？** 解压 ZIP，将直接包含 `shaders/` 的文件夹放入当前游戏实例的 `shaderpacks/` 文件夹。注意不要在光影包文件夹与 `shaders/` 之间多套一层目录。

## 按需调整

以下选项都可以在游戏内调整，**无需修改着色器文件**。菜单名称对应游戏内的简体中文界面。

| 我想要…… | 设置位置 | 建议从这里开始 |
| --- | --- | --- |
| **提高帧率** | 色彩管理与后处理 → FSR 3.1 / 抗锯齿与超分 | 保持 **FSR 时间抗锯齿 / 超分 (TAAU)** 开启，将 **FSR 渲染分辨率缩放**设为 **67%（质量）** 试试。更低的倍率可减少逐像素渲染开销，但会损失一些细节。 |
| **减少光照噪点** | 路径追踪 | 将**漫反射追踪分辨率**从 **1/4** 提高到 **1/2** 或 **1/1**，代价是更高的 GPU 开销。 |
| **降低反射开销** | 路径追踪 | 保持**粗糙镜面棋盘格半分辨率追踪**开启，**反射跳数**保持 **1 跳**。如果不需要在反射中看到生物和玩家，可以尝试关闭**实体反射**。 |
| **改变天空风格** | 物理大气与天空 | 在**体积云类型**中切换 Nubis 低云与方块云，再进入对应子菜单调整。**云影**可按需开启，默认关闭。 |
| **让贴图更有凹凸感** | 材质 | 使用带高度贴图的资源包，开启**方块视差 (LabPBR)**，再按喜好调整**最大视差深度**。 |
| **调整亮度或色彩** | 色彩管理与后处理 → 相机 | 在**曝光与测光**中调整亮度，在**白平衡**中调整色彩。手动设置色温与色调前，先关闭自动白平衡。 |

**默认起点**：原生分辨率 FSR 抗锯齿、1/4 漫反射追踪、粗糙反射棋盘格追踪，以及一次反射。超分辨率功能可用，但默认不降低渲染分辨率。

## 常见问题与反馈

### 必须使用 RTX 显卡吗？FSR 会生成额外帧吗？

都不是。光线追踪通过着色器代码执行，不依赖 RTX 专用硬件。这里的 FSR 用于**时间抗锯齿与超分辨率重建**，不包含帧生成。显卡和驱动仍需满足上方的运行要求。

### 为什么我的方块看起来不反光，也没有凹凸？

原版贴图不包含这些额外的材质信息。请添加 **LabPBR 1.3** 资源包，以使用其中制作的金属、光泽、法线及高度细节。高度效果还需要开启**方块视差**。

### 为什么移动时，光照或反射会发生变化？

光线追踪使用的是**摄像机周围的有限场景**，而不是整个已加载世界。提高 Minecraft 的渲染距离不会扩大这部分追踪场景。时间滤波与光照缓存也需要在移动或光照变化后逐步稳定，因此仍可能出现噪点、更新延迟或拖影。

### 光影加载失败，或者画面不正常怎么办？

先更新显卡驱动、核对所选后端的要求，再使用默认光影设置、不加载额外资源包进行测试。建议只保留对应 Iris 构建及其必需的渲染器与依赖；标准 OpenGL 路径下即为 Iris + Sodium。如果问题仅在 Vulkan 下出现，可以对比 OpenGL 路径，帮助定位原因。

[提交问题反馈](https://github.com/LycanW/Lumithos-shader/issues)时，请附上：

- Minecraft 版本、具体 Iris 构建／分支、**Vulkan 或 OpenGL 后端**、渲染器与依赖版本，以及光影的提交版本或下载日期。
- 显卡型号、驱动版本和操作系统。
- 相关光影设置、资源包和模组。
- 截图或短视频、复现步骤，以及游戏实例中 `logs/latest.log` 的相关报错。分享日志前，请移除个人信息。

## 技术细节

<details>
<summary>给好奇的玩家与开发者：渲染架构与源码导航</summary>

Lumithos 结合了光栅化、体素光线追踪、可选的屏幕空间追踪与时间重建。这是一套混合渲染方案，不代表每种效果都完全使用路径追踪。

- **混合体素场景**：以摄像机为中心的 **160 × 96 × 160** 网格，使用直接寻址的六面描述符表示完整方块，使用紧凑三角形记录表示非完整方块模型。遍历时通过 **16³ → 4³ → 1³** 层级跳过空区域。
  - 地形捕获：[`TerrainShadowVertex.glsl`](shaders/program/TerrainShadowVertex.glsl)、[`SceneVoxelization.glsl`](shaders/lib/SceneVoxelization.glsl)。
  - 几何与追踪：[`SceneGeo.glsl`](shaders/lib/SceneGeo.glsl)、[`Raytrace.glsl`](shaders/lib/Raytrace.glsl)。实体捕获使用 [`ShadowGeometry.glsl`](shaders/program/ShadowGeometry.glsl)。
- **表面辐照度缓存**：世界空间四路组相联哈希缓存，按 **0.5 / 1 / 2 / 4 格**四档细节层级存储有朝向表面片的 RGB 辐照度。更新从实际命中的表面位置发起追踪，通过独立阶段发布结果，并提供 vMF 路径引导。
  - [`RadianceCache.glsl`](shaders/lib/RadianceCache.glsl)、[`prepare3.csh`](shaders/prepare3.csh)、[`SurfaceCachePublish.glsl`](shaders/lib/SurfaceCachePublish.glsl)。
- **降噪**：漫反射与粗糙镜面反射分别使用 RELAX 风格滤波，包括快慢时间均值、历史裁剪及五次方差引导的 à-trous 滤波。确定性镜面方向绕过粗糙反射滤波；满足条件的平面金属镜面使用虚拟深度运动重投影。
  - [`LightFilter.glsl`](shaders/lib/LightFilter.glsl)、[`LightSpatial.glsl`](shaders/program/LightSpatial.glsl)、`deferred3.csh`–`deferred12.csh`。
- **抗锯齿与超分**：基于 **FSR 3.1.4** 的计算管线由 `composite.csh` 运行至 `composite_e.csh`，包含可选的 RCAS 锐化。
  - [`FSR3.glsl`](shaders/lib/FSR3.glsl)、[`RenderScale.glsl`](shaders/lib/RenderScale.glsl)。
- **云与材质**：Nubis 风格低云使用按视线方向组织的分块缓存，方块云提供另一种视觉风格。LabPBR 解码与地形视差效果独立于光追场景的几何表示。
  - [`Clouds.glsl`](shaders/lib/Clouds.glsl)、[`ScreenCloudTiles.glsl`](shaders/lib/ScreenCloudTiles.glsl)、[`GBufferOpaque.glsl`](shaders/program/GBufferOpaque.glsl)、[`BlockParallax.glsl`](shaders/lib/BlockParallax.glsl)。
  - [`cloud-preset.json`](cloud-preset.json) 保存低云的制作预设，并非游戏内可导入的光影设置文件。

</details>

## 许可与致谢

本项目采用 [GNU 通用公共许可证 v3.0](LICENSE)。

参考资料与第三方资源包括 [AMD FidelityFX FSR](https://github.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK)（MIT）及 [Christoph Peters 的免费蓝噪声纹理](https://momentsingraphics.de/BlueNoise.html)（CC0）。
