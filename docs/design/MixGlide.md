# MixGlide 应用图标

MixGlide 选定 Build 52 的蓝色双滑轨（Default）作为正式应用图标。深色、透明和着色外观随 macOS 设置切换。

两条滑轨上下错开，上方旋钮靠右，下方靠左。两条渐变的深色端都落在白色旋钮下方，方便在 Finder 小图标和首次使用引导中区分轨道与旋钮。

## 编辑源文件

用 Xcode 随附的 Icon Composer 打开 [AppIcon.icon](../../Resources/AppIcon.icon)。画布为 1024 × 1024。Xcode 通过 `ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon` 编译图标，系统负责外框蒙版。修改形状时保持 SVG 的完整画布和坐标，避免导出工具自动按图形裁切。

| 从后到前 | 图形 | 在 Icon Composer 中调整 |
| --- | --- | --- |
| 画布 | [背景配置](../../Resources/AppIcon.icon/icon.json) | 默认蓝色渐变，深色模式降低亮度，Mono 使用深灰底 |
| Flow | [两道弧光](../../Resources/AppIcon.icon/Assets/00-Flow.svg) | 默认不透明度 60%，深色 19%，Mono 隐藏 |
| Tracks | [上轨](../../Resources/AppIcon.icon/Assets/01-Upper-Track.svg)、[下轨](../../Resources/AppIcon.icon/Assets/02-Lower-Track.svg) | 两条 640 × 208 的胶囊之间留 64 点。原生彩色投影，Mono 使用中灰 |
| Thumbs | [上旋钮](../../Resources/AppIcon.icon/Assets/03-Upper-Thumb.svg)、[下旋钮](../../Resources/AppIcon.icon/Assets/04-Lower-Thumb.svg) | 直径 176，离轨道端部 16 点。使用中性投影，Mono 使用白色 |

滑轨和旋钮各自采用组内合并光照（Combined），每个形状仍能独立编辑。这样在小尺寸和透明模式下可避免分开计算光照时观察到的细缝。高光、折射、模糊和投影由材质控制。调整折射时同时复核两代系统的预览。

[菜单栏图标](../../Sources/MixGlideMark.swift)独立使用 18 点单色模板，系统随菜单栏背景着色。左上角圆点表示仍持有音频会话。

## 验收

1. 在项目根目录运行 `./Tools/DesignPreview/render-icon.sh`。它使用 Xcode 27 附带的 Icon Composer 渲染器，在 `build/icon-preview/` 分别生成 macOS 26 和 27 的默认、深色、浅色透明、深色透明、浅色着色和深色着色预览。这是两套设计预览，实际系统验收需分别进行。
2. 检查两枚旋钮是否清晰，缩小后两条轨道之间应当留白。透明和着色模式共用 Mono 配置，注意弧光有无干扰，旋钮有无与底色混在一起。
3. 构建后检查应用包内的 `Assets.car` 与 `AppIcon.icns`。原位替换后检查首次使用引导、「设置 → 通用」和菜单栏。不要为显示引导重置用户偏好。

设计参考来自 Apple 的 [WWDC25 图标设计讲解](https://developer.apple.com/videos/play/wwdc2025/220/)、[Icon Composer 分层演示](https://developer.apple.com/videos/play/wwdc2025/361/)和[新版材质说明](https://developer.apple.com/icon-composer/)。

## Build 51 设计来源

上一版使用 OpenAI Image 根据选定的双滑块方案生成单张 PNG。Build 52 的图形用 SVG 重新绘制。下面保留旧图的生成记录。

<details>
<summary>查看旧版提示词</summary>

```text
Use case: precise-object-edit, final production brand icon source for macOS. Use the supplied MixGlide concept sheet as reference and produce ONLY the square artwork from the blue app icon in the upper left. Recreate that exact distinctive emblem. The output itself must be a 1:1 square, opaque full-bleed image of the blue artwork. Let the deep midnight navy to rich sapphire soft flowing light fill the entire canvas out to every edge and ALL FOUR CORNERS. No pre-rounded icon silhouette, no bezel, no border, no external shadow, no margin, no grey backdrop. The OS will mask it later. Exactly TWO distinct perfectly horizontal straight parallel pill-shaped volume tracks, each 63% of the image width x 19% of image height. Center top track at (59%,37%) and bottom track at (41%,63%). Upper pill is offset to the RIGHT and has one bright frosted pearl-white circular slider at its RIGHT end. Bottom pill offset LEFT and its identical pearl-white circular slider at its LEFT end. Subtly sculpted translucent gradient from ice cyan at left to saturated ultramarine at right, with restrained fine specular edge highlights and subtle contact shadow. Precise clear geometry and calm depth, beautifully readable when tiny. Keep the silky subtle blue background light streaks from the icon in the reference, reduce glare a little. All pixels outside the mark should be deep blue. No text, letters, UI, popover, other icons, desktop, grid, stars, mockups or extra shapes. Square full frame.
```

</details>
