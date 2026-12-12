# MixGlide 0.3.0 · Build 55

MixGlide 是面向 Apple Silicon 和 macOS 26+ 的原生菜单栏混音工具。支持分应用调音、静音、独立输出、按设备记忆音量和可选的实时电平。英文和简体中文随 macOS 应用语言设置。

## 构建与使用

使用 Xcode 打开 `MixGlide.xcodeproj`。本版使用 Xcode 27.2 构建，最低运行版本为 macOS 26。无需第三方包、音频驱动或系统扩展。以下命令构建带本机验收功能的沙盒内测包。

```sh
./scripts/build.sh
open build/MixGlide.app
```

本机内测脚本使用 ad-hoc 签名。开发证书的归档验证见[签名检查](docs/STORE.md#构建与审核)。首次启用应用音频处理时，按 macOS 的提示决定是否授予系统音频录制权限。重新构建后可能需要再次确认。默认关闭处理。MixGlide 不使用麦克风，不保存录音、不上传音频。

- 菜单栏双滑块左上角的圆点表示 MixGlide 仍持有音频会话。把指针移到图标上可以查看状态。
- 在顶部选择系统默认输出。支持原生音量时直接调节，符合条件的固定电平设备可手动开启软件音量。关闭后可能恢复原始响度。
- 胶囊布局支持整行拖动和滚轮调音，经典布局使用滑块。点击百分比可输入 0–100。点击行内「…」或独立设备名，可打开菜单，操作包括置顶、输出、设备音量记忆和忽略应用。
- 行尾感叹号打开异常详情，可用时提供手动重试。图标上的小波形只表示近期观察到活动输出流，无法证明已出声。
- 新建音量场景时，默认列出面板中的应用和当前能识别的已配置应用。点「显示全部」可按名称或标识符搜索其他可调音的进程。收起后保留已勾选项。
- 顶部「…」菜单提供音量场景、撤销和设置。设置中的「外观」可预览布局、百分比和电平。「通用」管理登录项、快捷键和诊断。「应用」可打开音量场景，按应用管理置顶、忽略、设备音量记忆和独立输出，应用未运行时也可移除配置。

## 从 AppMixer 升级

本地内测由项目根目录的 `swift scripts/replace-running.swift build/<候选目录>` 原位替换，要求只有一个本项目的内测实例。首次切换到 `com.aruistar.mixglide` 时，脚本在旧版退出后迁移偏好，保留旧版及原有偏好。应用调音不会自动开启，系统授权和登录项不迁移。直接打开 ZIP 中的应用或运行 Xcode 工程不执行跨应用迁移。

「设置 → 通用」可打开隐私政策。详见[本机数据说明](docs/PRIVACY.md)和[上架核对清单](docs/STORE.md)。

## 验证与设备边界

推送到 `main` 后，[MixGlide CI](docs/XCODE-CLOUD.md) 会在 Xcode Cloud 构建 macOS 应用，检查生成的应用包并运行离线回归。在 Xcode 的报告导航器（⌘9）切到 Cloud 可查看结果。工作流不分发应用。

```sh
./Tests/run-offline-checks.sh  # 单独跑模拟路由、DSP、系统输出和启动选项
./scripts/check.sh
./Tests/run-headless-acceptance.sh
./scripts/build-fixtures.sh  # 可选，只构建两路本地测试音
./scripts/check-archive.sh   # 检查不含内测入口的 Release 归档
./Tools/DesignPreview/render-icon.sh  # 用 Icon Composer 导出两代 macOS 图标预览
```

`build/Tone A.app`（440 Hz）和 `build/Tone B.app`（660 Hz）须手动点播放。[五分钟真机验收](docs/五分钟真机验收.md)给出低音量操作和停止条件。离线回归和签名启动无法代替真实双音源、设备拔插、听感或 VoiceOver 验证。

- 共享 WebKit 进程会额外使用 macOS 未公开的可选归属查询。无法确认宿主的网页音频不会自动归给 Safari，也不会显示可调音量条。可从「… → 关于网页音频」查看说明。
- 未开启实时电平和软件音量时，默认 100%、未静音且跟随系统的应用不建立捕获。应用输出接管只支持可验证的输出专用立体声路径。带输入流的设备、AirPlay 和聚合设备的 App 单独路由不在当前支持范围。系统默认输出菜单的设备可选条件独立于 App 路由。
- 显式输出不可用时等待原设备，可手动改回跟随系统。系统重新路由、新进程首次发声以及授权变动等场景仍可能出现未预期的原生播放。
- 使用 `./scripts/build-beta.sh --live-readonly` 构建独立内测包并执行只读设备检查。详见[内测说明](docs/BETA-0.3.0.md)。

## 项目文档

- [架构与边界](docs/ARCHITECTURE.md) · [路由安全审计](docs/ROUTE-AUDIT-0.1.1.md)
- [验证记录](docs/VALIDATION.md) · [隔离音频回归](docs/TEST_REVIEW.md) · [阶段变更与实测状态](docs/阶段复核.md)
- [MixGlide 图标与编辑说明](docs/design/MixGlide.md) · [Compact 设计说明](docs/design/AppMixer-Compact-设计说明.md) · [路线图与后续验收](docs/功能迭代路线图.md) · [公开问题证据与用例](docs/EVIDENCE.md)

## 开源许可

[MixGlide](https://github.com/ximatai/MixGlide) 是免费开源软件，采用 [GNU 通用公共许可证第 3 版](LICENSE)（`GPL-3.0-only`）。

MixGlide is free and open-source software licensed under the [GNU General Public License, version 3 only](LICENSE).
