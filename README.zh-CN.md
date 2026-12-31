<h1 align="center">Lumithos</h1>

<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong>
</p>

<p align="center">
  <em>Lumi Mythos</em><br>
  为 Minecraft Java 版打造的实时混合路径追踪光影包。<br>
  <strong>彩色间接光照 · 精细几何反射 · 体积云与天空</strong>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/backend-Vulkan_recommended-b44957?style=flat-square" alt="优先推荐 Vulkan">
  <img src="https://img.shields.io/badge/loader-Iris-7256cf?style=flat-square" alt="需要 Iris">
  <img src="https://img.shields.io/badge/materials-LabPBR_1.3-25877c?style=flat-square" alt="支持 LabPBR 1.3 材质">
  <img src="https://img.shields.io/badge/core-Lumi--FX-3b82f6?style=flat-square" alt="基于 Lumi-FX 核心">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-blue?style=flat-square" alt="许可协议：GPL v3.0"></a>
</p>

<p align="center">
  <a href="#特色亮点">特色</a>
  · <a href="#安装方法">安装</a>
  · <a href="#运行要求">运行要求</a>
  · <a href="#性能参考">性能参考</a>
  · <a href="#按需调整">设置指南</a>
  · <a href="#常见问题与反馈">帮助</a>
</p>

> [!TIP]
> **优先推荐 Vulkan。** 项目实测已确认 Lumithos 能在支持 Vulkan 的 Iris 版本上成功运行，且相比 OpenGL 运行更流畅。

## 特色亮点

Lumithos 关注光线如何照亮你的建筑：发光方块照亮周围空间，表面的颜色通过光线反弹影响邻近物体，而反射中的建筑也不再只有完整方块的轮廓。它与主打轻量高效路线的姊妹光影包 [**Luminuet**](https://github.com/LycanW/Luminuet-shader) 通过 [`Lumi-FX`](https://github.com/LycanW/Lumi-FX) 共享大气、体积云、水体、材质与后处理核心。

### 不止完整方块的反射

楼梯、台阶、栅栏和火把在反射中保留模型轮廓，附近的实体也能入镜。不透明表面的反射使用体素场景追踪。水面和玻璃还可以利用当前帧的深度金字塔追踪屏幕空间反射。

### 两种不同造型的体积云

Nubis 风格低云可以形成连片云带或分散云群，并调整云型、厚度与侵蚀细节。方块云则保留 Minecraft 的块状风格，用圆润的体积边缘和柔和轮廓表现云气。

### 主世界程序化银河

环绕天空的银盘、偏暖的银心、遮挡星光的暗尘和密集星群共同组成夜空银河。它不是一张天空盒贴图，而是由着色器程序生成，并随世界时间旋转。

### 沿裂隙爆发的末地星云

紫蓝色云团与暗尘构成一片相连的星云。末地闪光发生时，原有裂隙迸发亮光，并形成集中的爆发核心。

### 保留像素轮廓的方块视差

搭配高度贴图资源包，不透明方块表面可以通过视差呈现像素化凹槽与侧壁。从斜角观察时，看到的不只是法线贴图带来的明暗变化，还有表面的深度。

<details>
<summary>其他支持的功能</summary>

| 类别 | 功能 |
| --- | --- |
| **光照** | 彩色间接光照、方块光源采样，以及染色玻璃的透光染色。 |
| **大气** | 物理大气透视、昼夜山谷雾、体积丁达尔光束，以及可调太阳轨道倾角。 |
| **水体** | 动态水波、水波视差、折射与水底色散焦散。 |
| **材质** | LabPBR 1.3 金属、粗糙度、法线、自发光与雨天湿润效果。 |
| **画质** | 时间降噪、FSR 3.1 抗锯齿与超分辨率、RCAS 锐化和辉光。 |
| **相机** | 多区域与点测光、自动曝光与白平衡、可选取景直方图，以及四种色调映射。 |

</details>

**PBR 资源包不是必需的。** 原版贴图也能使用；LabPBR 资源包提供额外贴图，用于表现更精细的材质效果。

## 运行要求

| 项目 | 要求 |
| --- | --- |
| **游戏** | Minecraft Java 版。 |
| **推荐配置** | **支持 Vulkan 的 Iris 版本**，以及该版本要求的渲染器与依赖。请使用与你的 Minecraft 版本匹配的版本，并启用 Vulkan 后端。 |
| **OpenGL 备选** | 标准版 [Iris](https://irisshaders.dev/) + [Sodium](https://modrinth.com/mod/sodium)，版本需与 Minecraft 匹配。**不支持 OptiFine**。 |
| **显卡支持** | 已在主流 **NVIDIA、AMD、Intel** 显卡上通过可用性测试，建议更新至较新的显卡驱动。 |
| **资源包** | 无强制要求。如需资源包制作的 PBR 材质和方块凹凸效果，请使用 **LabPBR 1.3** 资源包。 |

> [!NOTE]
> 本仓库在 `shaders/lib/` 和 `shaders/program/` 内置 [Lumi-FX](https://github.com/LycanW/Lumi-FX) 源码，资源与许可保留在 `shaders/fx/`。下载 GitHub ZIP 后解压，将直接包含 `shaders/` 的文件夹放入 `shaderpacks/`。

## 性能参考

日常游玩的测试配置与表现：

| 项目 | 参考配置与表现 |
| --- | --- |
| **CPU** | AMD Ryzen 9 7900X |
| **显卡** | Intel Arc A770 |
| **内存** | 32 GB |
| **分辨率** | 1920 × 1080，原生分辨率 |
| **光影设置** | 测试时的旧默认设置，1/4 漫反射追踪、粗糙镜面棋盘格追踪，不启用超分辨率 |
| **运行表现** | 普通游玩场景约 **60 FPS** |

## 安装方法

1. **优先推荐 Vulkan**：安装与你的 Minecraft 版本匹配、支持 Vulkan 的 Iris 构建，按该构建的说明配置渲染器与依赖，并启用 Vulkan 后端。
   - **OpenGL 备选**：安装与你的 Minecraft 版本匹配的标准版 **Iris + Sodium**，然后启动对应的游戏实例。
2. 如使用 Git 安装，在游戏实例的 `shaderpacks/` 目录中执行以下命令。
   ```bash
   git clone https://github.com/LycanW/Lumithos-shader.git Lumithos
   ```
3. 在游戏中打开 **选项 → 视频设置 → 光影包**，选择 **Lumithos** 并应用。
4. 建议先使用默认设置。需要调整时，再打开**光影包设置**。

**列表里找不到？** 请确认 `shaderpacks/` 下直接对应的光影包文件夹内包含 `shaders/`（含 `lib/`、`program/` 和 `fx/`）。注意不要在光影包文件夹与 `shaders/` 之间多套一层目录。

## 按需调整

以下选项都可以在游戏内调整，**无需修改着色器文件**。菜单名称对应游戏内的简体中文界面。

| 我想要…… | 设置位置 | 建议从这里开始 |
| --- | --- | --- |
| **提高帧率** | 色彩管理与后处理 → FSR 3.1 / 抗锯齿与超分 | 保持 **FSR 时间抗锯齿 / 超分 (TAAU)** 开启，将 **FSR 渲染分辨率缩放**设为 **67%（质量）** 试试。更低的倍率可减少逐像素渲染开销，但会损失一些细节。 |
| **降低漫反射开销** | 路径追踪 | 将**漫反射追踪分辨率**从 **1/1** 降至 **1/2** 或 **1/4**。转身时新露出的表面会收到更少的样本。 |
| **降低反射开销** | 路径追踪 | 将**反射跳数**从 **3 跳**降至 **1 跳**。还可以开启**粗糙镜面棋盘格半分辨率追踪**。如果不需要在反射中看到生物和玩家，可以尝试关闭**实体反射**。 |
| **改变天空风格** | 物理大气与天空 | 在**体积云类型**中切换 Nubis 低云与方块云，再进入对应子菜单调整。**云影**可按需开启，默认关闭。 |
| **让贴图更有凹凸感** | 材质 | 使用带高度贴图的资源包，开启**方块视差 (LabPBR)**，再按喜好调整**最大视差深度**。 |
| **调整亮度或色彩** | 色彩管理与后处理 → 相机 | 在**曝光与测光**中调整亮度，在**白平衡**中调整色彩。手动设置色温与色调前，先关闭自动白平衡。 |

Lumithos 默认采用**全分辨率漫反射与镜面追踪**，镜面反射最多追踪 **3 跳**，并使用原生分辨率 FSR 抗锯齿。超分辨率和粗糙镜面棋盘格追踪默认关闭。

## 常见问题与反馈

### 必须使用 RTX 显卡吗？FSR 会生成额外帧吗？

都不是。光线追踪通过着色器代码执行，不依赖 RTX 专用硬件。这里的 FSR 用于**时间抗锯齿与超分辨率重建**，不包含帧生成。显卡和驱动仍需满足上方的运行要求。

### 为什么我的方块看起来不反光，也没有凹凸？

原版贴图不包含这些额外的材质信息。请添加 **LabPBR 1.3** 资源包，以使用其中制作的金属、光泽、法线及高度细节。高度效果还需要开启**方块视差**。

### 为什么移动时，光照或反射会发生变化？

光线追踪使用的是**摄像机周围的有限场景**，而不是整个已加载世界。提高 Minecraft 的渲染距离不会扩大这部分追踪场景。时间滤波与光照缓存也需要在移动或光照变化后逐步稳定，因此仍可能出现噪点、更新延迟或拖影。

### 光影加载失败，或者画面不正常怎么办？

先更新显卡驱动、核对所选后端的要求，并确认 `shaders/lib/`、`shaders/program/` 和 `shaders/fx/` 文件完整；再使用默认光影设置、不加载额外资源包进行测试。建议只保留对应 Iris 构建及其必需的渲染器与依赖；标准 OpenGL 路径下即为 Iris + Sodium。如果问题仅在 Vulkan 下出现，可以对比 OpenGL 路径，帮助定位原因。

[提交问题反馈](https://github.com/LycanW/Lumithos-shader/issues)时，请附上：

- Minecraft 版本、具体 Iris 构建／分支、**Vulkan 或 OpenGL 后端**、渲染器与依赖版本，以及光影的提交版本或下载日期。
- 显卡型号、驱动版本和操作系统。
- 相关光影设置、资源包和模组。
- 截图或短视频、复现步骤，以及游戏实例中 `logs/latest.log` 的相关报错。分享日志前，请移除个人信息。

## 技术细节

<details>
<summary>这些效果背后的实现</summary>

这里挑几处与画面特色有关的实现：

- **两条几何轨道**：完整方块使用紧凑的六面描述符，非完整方块使用三角形记录，保留仅用立方体表示场景时会丢失的形状。地形在阴影顶点阶段以无几何着色器（Non-GS）方式捕获，实体通过三角形捕获；追踪时利用 **16³ → 4³ → 1³** 层级跳过空区域。
  - 地形捕获：[`shadow_solid_vertex.glsl`](shaders/program/passes/shadow_solid_vertex.glsl)、[`SceneVoxelization.glsl`](shaders/lib/scene/SceneVoxelization.glsl)。
  - 几何与追踪：[`SceneGeo.glsl`](shaders/lib/scene/SceneGeo.glsl)、[`Raytrace.glsl`](shaders/lib/trace/Raytrace.glsl)。实体捕获使用 [`ShadowGeometry.glsl`](shaders/lib/scene/ShadowGeometry.glsl)。
- **把光照缓存到表面上**。世界空间哈希表按表面位置和朝向保存 RGB 辐照度，用四档细节层级复用不同距离的光照。本帧单独累积新样本，下一帧在光追开始前统一发布。
  - [`RadianceCache.glsl`](shaders/lib/cache/RadianceCache.glsl)、[`composite.glsl`](shaders/program/passes/composite.glsl)、[`prepare4.glsl`](shaders/program/passes/prepare4.glsl)。
- **共享 `Lumi-FX` 视觉核心**：体积云、大气透视、银河、末地星云、方块视差、水体光学、FSR 3.1 TAAU 与相机测光均使用 `shaders/lib/` 和 `shaders/program/` 内置的 [`Lumi-FX`](https://github.com/LycanW/Lumi-FX) 源码：
  - **体积云与分块缓存**：[`NubisLowClouds.glsl`](shaders/lib/environment/NubisLowClouds.glsl)、[`Clouds.glsl`](shaders/lib/environment/Clouds.glsl)、[`ScreenCloudTiles.glsl`](shaders/lib/environment/ScreenCloudTiles.glsl)。
  - **逐纹素视差求交**：[`BlockParallax.glsl`](shaders/lib/surface/BlockParallax.glsl)、[`GBufferOpaque.glsl`](shaders/lib/surface/GBufferOpaque.glsl)。
  - **程序化银河**：[`Atmosphere.glsl`](shaders/lib/environment/Atmosphere.glsl)（`evalStarfield()`、`galacticStars()`）。
  - **末地星云与闪光爆发**：[`DimensionEnvironment.glsl`](shaders/lib/environment/DimensionEnvironment.glsl)（`endRiftCoordinate()`、`endBurstCenter()`、`evalEndEnvironment()`）。

</details>

## 许可与致谢

本项目采用 [GNU 通用公共许可证 v3.0](LICENSE)。

参考资料与第三方资源包括 [AMD FidelityFX FSR](https://github.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK)（MIT）及 [Christoph Peters 的免费蓝噪声纹理](https://momentsingraphics.de/BlueNoise.html)（CC0）。
