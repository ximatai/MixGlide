<p align="center"><img src="docs/images/MixGlide.png" width="108" alt="MixGlide 应用图标"></p>

<h1 align="center">MixGlide</h1>
<p align="center">在 Mac 菜单栏里，单独调节每个应用的音量和输出设备。</p>
<p align="center">
  <a href="https://github.com/ximatai/MixGlide/actions/workflows/ci.yml"><img alt="MixGlide CI" src="https://github.com/ximatai/MixGlide/actions/workflows/ci.yml/badge.svg?branch=main"></a>
  · macOS 26+ · Apple Silicon · <a href="LICENSE">GPL-3.0-only</a>
</p>
<p align="center"><a href="README.md">English</a> · 简体中文 · <a href="https://github.com/ximatai/MixGlide/releases">版本下载</a> · <a href="docs/PRIVACY.md">隐私说明</a></p>

把浏览器的声音调小，音乐照常播放。让一个播放器单独走另一台立体声设备，或把常用音量保存成场景。MixGlide 免费开源，使用 Swift、SwiftUI 和 Core Audio 开发，无需账号、额外声卡驱动或系统扩展。

| 胶囊布局 | 经典布局 |
| :---: | :---: |
| ![深色胶囊布局，胶囊底部的渐变显示实时电平](docs/images/capsule-zh-Hans.png) | ![浅色经典布局，应用右侧有独立滑块和静音按钮](docs/images/classic-zh-Hans.png) |

*面板使用模拟的应用和音量数据展示。两种布局均可切换深浅外观。*

## 开始使用

**[下载 MixGlide 0.5.0 正式版](https://github.com/ximatai/MixGlide/releases/download/v0.5.0/MixGlide-0.5.0-arm64.dmg)** · [版本说明与校验和](https://github.com/ximatai/MixGlide/releases/tag/v0.5.0)

需要搭载 Apple 芯片、运行 macOS 26 或更高版本的 Mac。应用和安装包均已完成 Developer ID 签名和 Apple 公证。先退出正在运行的旧版，打开 DMG，将 MixGlide 拖到「应用程序」。也可以[从源码构建](#从源码构建)。

**软件更新。** 已发布的 0.3.0 预览版需要手动升级一次，安装支持应用内更新的版本。在调音面板打开「… → 检查更新」。发现新版后，同一位置会显示「更新至」和版本号。也可以在「设置 → 通用 → 软件更新」中手动检查或开启每日自动检查。你可以自行选择安装时间。重启期间调音会短暂中断，原声可能更响。本机测试版只提供 GitHub 版本链接。

1. 打开 MixGlide，点击菜单栏图标（默认为双滑杆）。先用较低的音量播放一段声音。
2. 左右拖动应用行，按提示确认「开始处理」。macOS 可能请求系统音频录制权限。如果系统要求重开，请重新打开同一份应用。
3. 在胶囊布局中点击应用图标切换静音，经典布局使用扬声器按钮。点击百分比可直接输入 0–100 的数值。

首次打开时默认关闭应用调音。菜单栏图标旁的圆点表示仍持有音频会话。音频仅在本机内存中处理，不读取麦克风、不保存录音、不上传音频。[了解隐私细节](docs/PRIVACY.md)

## 常用操作

| 要做什么 | 怎么操作 |
| --- | --- |
| 悬浮调音 | 在顶栏「…」选「切换为悬浮窗」。拖动顶部横条移动，点图钉或在「…」里切换「始终置顶」，点最右侧按钮收回菜单栏。未置顶且被普通窗口遮挡时，点菜单栏图标或按快捷键可找回调音面板，再次触发即可关闭。窗口模式、位置和置顶选择会保留。 |
| 自定义面板快捷键 | 在「设置 → 通用」点快捷键旁的铅笔，按下新组合，再打开右侧开关。默认 ⌃⇧⌘M，按 Esc 取消录制。 |
| 快速调音 | 两种布局都可以在应用行上滚动调节音量。按住 Option 滚动可浏览长列表。 |
| 切换布局 | 在右上角「…」菜单中切换经典布局和胶囊布局。 |
| 打开应用 | 双击应用名称可唤回正在运行的应用，或启动尚未运行的收藏应用。 |
| 调整顺序 | 上下拖动应用名称可在组内排序，收藏始终置顶。按 Esc 取消拖动，在右上角「…」菜单中选择「恢复默认排序」可重置两组顺序。 |
| 独立输出与音量记忆 | 悬停后点行内「…」或设备名，选择设备或「跟随系统」，也可以开启「按设备记住音量」。 |
| 收藏或忽略应用 | 从应用行菜单选择「收藏应用」后，应用退出仍常驻顶部，可预调音量和静音。取消收藏会保留音量。可在「设置 → 应用」管理收藏和忽略列表。 |
| 撤销上次调节 | 面板获得焦点时按 ⌘Z，或打开顶栏「…」撤销上一次应用音量、静音或音量场景调整。 |
| 切换多组音量 | 打开顶栏「… → 音量场景」，先预览变化，再应用。 |
| 更换菜单栏图标 | 在「设置 → 外观 → 菜单栏图标」选择双滑杆、调音台、声波或经典喇叭。经典喇叭随当前输出音量变化，静音时显示斜杠。悬停可查看音量或静音状态。图标旁的小圆点表示正在使用系统音频。 |
| 更换强调色 | 默认跟随 macOS 强调色。也可以在「设置 → 外观 → 强调色」中选择六种预设配色之一。两种布局的滑杆、选中状态和实时电平共用强调色。 |
| 查看实时电平 | 在顶栏菜单或「设置 → 外观」中开启「实时电平」。在胶囊布局开启实时电平后，可在「设置 → 外观」选择「电平样式」。实时电平默认关闭。开关、样式和颜色会自动保存，只有打开音量面板时才会监测电平。横向填充表示设定音量。经典布局在应用图标左侧显示电平条。 |
| 调节没有硬件音量的显示器 | 用未单独调音的应用在该设备上播放声音，再在顶栏启用软件音量。 |

**暂停处理、退出或关闭软件音量前，先降低物理输出音量。** 恢复原声时，声音可能突然变大。

## 兼容性

- **浏览器**按应用调音，同一浏览器的标签页共用音量。识别共享 WebKit 进程时会用到 macOS 未公开的可选接口，系统更新后可能失效。无法确认归属时，请在网页播放器内调节，可从「… → 网页音频调节说明」查看说明。
- **独立路由**目前仅支持能确认的纯输出立体声路径。带输入流的双工设备、AirPlay 和聚合设备暂不支持应用独立路由。系统输出菜单可选的设备范围可能更广。
- **设备断开**后，MixGlide 会等待已选设备恢复。设备或进程变化时，macOS 仍可能重新分配原始声音。恢复播放前请先确认输出位置。

## 从源码构建

需要 Apple Silicon、macOS 26 或更高版本和 Xcode 27.1 或更高版本。分层图标依赖新版 Xcode。首次构建时，Xcode 会下载指定版本的 [Sparkle](https://sparkle-project.org/)。

```sh
git clone https://github.com/ximatai/MixGlide.git
cd MixGlide
./scripts/build.sh
open build/local.noindex/MixGlide.app
```

该命令生成带诊断入口的本地临时签名内测包。也可以打开 `MixGlide.xcodeproj`，选择共享的 MixGlide 方案。正式归档不包含本机验收命令。

## 开发与反馈

- [贡献与测试](CONTRIBUTING.md) · [架构与边界](docs/ARCHITECTURE.md) · [验证记录](docs/VALIDATION.md)
- [双音源验收](docs/五分钟真机验收.md) · [按改动选择验收项](docs/RELEASE.md#before-tagging)
- [发布流程](docs/CLOUD-RELEASE.md#release) · [提交问题](https://github.com/ximatai/MixGlide/issues/new)

MixGlide 采用 [GNU 通用公共许可证第 3 版](LICENSE)（GPL-3.0-only）。
