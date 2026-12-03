# AppMixer 0.1.6 — local engineering preview

独立实现的 Apple Silicon / macOS 26+ 菜单栏音频工具。原生 A / Compact 面板：每应用一行，行首固定按钮、图标与名称、180 pt 音量滑块、地区感知百分比、独立静音、单输出原生菜单。英语回退与简体中文随 macOS 应用语言选择，没有自造语言切换。

**这是一份可构建、可启动的工程预览，不是已通过真实两应用音频验收的日用版本。** 本轮未授予系统音频录制权限，未实际接管任何应用；不能把单测、合成源或成功构建当成声音已生效。实际菜单面板检查还被 Computer Use 的 AppMixer 访问确认阻塞。

## 本机交付

下列路径均相对于项目根目录。

- 源码：`Sources/`，可选本地测试音源：`Tools/ToneSource.swift`
- 本地交付：`build/0.1.6/AppMixer.app`。手动从源码复建的默认产物为 `build/AppMixer.app`。
- 两个可选验收音源：`build/Tone A.app`（440 Hz）、`build/Tone B.app`（660 Hz）。点击“播放”才输出低振幅信号，均未自动播放。
- 架构与复盘：`docs/ARCHITECTURE.md`
- 实测、性能和人工验收：`docs/VALIDATION.md`
- 一手问题到验收用例的映射：`docs/EVIDENCE.md`
- 独立回归与复核记录：`docs/TEST_REVIEW.md`

## 构建与检查

本机实际：the test Mac，arm64，系统报告 macOS 27.2.1 (26B131)，Xcode 27.2 (27B52)，Swift 6.4.2，SDK 27.2。部署目标仍为 macOS 26.0；使用 SDK 不等于依赖 macOS 27 API。

```sh
./scripts/build.sh
./scripts/check.sh
./Tests/run-route-dsp.sh
./scripts/check-localization.sh
./scripts/build-fixtures.sh  # 可选；只构建，不播放
open build/AppMixer.app
```

无需第三方包、不安装驱动或系统扩展。构建脚本使用本机 Xcode 的 `swiftc`、`clang`、`xcstringstool` 和临时本地 ad-hoc 签名。没有公证或发布；不会修改系统安全设置。重新签名或重建后，系统可能要求再次授权。

只读检查（不创建 tap、不触发录制）：

```sh
build/AppMixer.app/Contents/MacOS/AppMixer --inventory
build/AppMixer.app/Contents/MacOS/AppMixer --self-test
```

## 首次使用与最少人工步骤

在 mini 前，用[五分钟真机验收](docs/五分钟真机验收.md)从 Finder 完成内置扬声器、首次处理、双音源和面板检查。设备变化、通话与系统兼容性在基础验收通过后再测。

“启用处理”的选择保存于 AppMixer 自身偏好；初次安装默认为关闭。用户以后手动启动 AppMixer 时会按此前启用选择尝试恢复，但不会把保存值当成权限已获准或设备已播放的证据。没有启用开机启动。

## 明确的首版限制

- 首版只接管被修改的应用；默认 100%、未静音、跟随系统的应用不创建 tap。设置以 Bundle ID 与设备 UID 保存，不用显示名称识别设备。
- 仅支持可验证的输出专用、Float32、本机字节序 packed、立体声、匹配采样率路径。不更改设备格式。AirPlay、自建聚合设备、多输出不在范围。
- **带物理输入流的输出设备暂不接管**，包括部分蓝牙耳机、USB 声卡和本机现有双工虚拟设备。原因是本轮未证明其聚合流身份，不能冒险读取麦克风。它们在菜单禁用；这是真实设备支持缺口，不是已完成的蓝牙功能。
- 无法证明宿主的共享 WebKit 辅助进程显示为未知且禁用控制；不会把不同应用的共享 helper 合并后一起调整。Chromium 等可由外围 `.app` 和父进程识别的 helper 才归并。
- 指定设备不可用时不主动选择扬声器，保留源静音请求并等待；可手动选“跟随系统”。系统自身的回退、权限撤销、音频服务重启、新 helper 首次发声及发现之前的瞬间仍可能漏播；不承诺零漏播。
- “Rendering / 正在渲染”仅表示向目标输出缓冲区写入过帧，不等于设备物理发声或用户听到。没有测得通用延迟数字。
- 深浅色、VoiceOver、键盘焦点、降低透明度、多屏右边缘和最终面板布局尚未实际操作验收。完整清单见 VALIDATION。

没有 EQ、AirPlay、多输出、麦克风、全局快捷键、账户、遥测、后台上传或付费。没有 fork 或读取/复制竞品源码、资源、界面实现、PR diff；只阅读 Apple 公共 API 文档与竞品的问题描述、评论、发布说明和 PR 元数据。

## 0.1.1 route audit

Build 2 adds current-request activation, explicit-source retention on route faults, and hard fencing before output teardown. See [the 0.1.1 audit and verification](docs/ROUTE-AUDIT-0.1.1.md). Earlier performance measurements describe build 1.

## 阶段复盘

- [架构复盘](docs/阶段架构复盘.md)记录线程边界、生命周期、权限与风险。
- [业务功能复盘](docs/阶段业务功能复盘.md)记录 A 版范围、验证证据与人工验收顺序。

- [功能迭代路线图与 0.1.2 验收入口](docs/功能迭代路线图.md)

## 面板操作

- 通过应用图标前的图钉固定或取消固定。固定按 Bundle ID 单独保存在本机，退出应用或重启 AppMixer 后仍可见；只固定不会接管音频。
- 行菜单的“重置音量”设为 100% 并取消静音，保留原输出选择。已选设备断开仍等待同一 UID。“恢复默认”还是单独的完整重置。
- 通过面板标题菜单复制诊断。剪贴板只有版本、启用与授权状态，以及路由相关计数。系统授权显示未知，应用内明确不启用单独记为拒绝。
- 当前验证范围和键盘/VoiceOver 人工清单见[功能迭代路线图](docs/功能迭代路线图.md#013-验收)。

阶段复核与跟进规则见[复核记录](docs/阶段复核.md)。

## 0.1.4 添加常用 App

打开标题右侧的操作菜单，选「添加常用 App…」，在原生选取器里选择本地 `.app`。添加常用即固定。未运行的应用也可先调音量；预设只保存。如果当前音频处理关闭，日后需要处理时，从标题菜单选「启用音频处理」。如果已经启用，预设由已有的发现和路由流程处理。

固定记录只保存 Bundle ID 和名称。固定项已有个性设置时，原设置保留；移除固定也保留这些设置。相同 Bundle ID 只出现一次，同名不同 ID 分开显示。已被发现的应用沿用当前行，未发现的应用用保存名称显示，不启动或接管。固定记录不保存所选路径，旧固定记录中的路径会移除。

## 0.1.5 Compact 面板

行首图钉用轮廓或实心区分固定状态。音量滑块保持 180 pt，系统菜单仍保留完整设备名称。所选设备掉线时，输出格显示「未连接」；可从菜单查看原设备全名，当前处理状态在输出控件的帮助与 VoiceOver 值中。标题右侧操作菜单包含添加常用、启用或暂停、重试、复制诊断与退出。

从项目根目录运行 `./Tools/DesignPreview/render.sh --production`，可用模拟应用与设备数据离屏渲染生产面板。实际键盘、VoiceOver 和输出结果仍按[阶段复核](docs/阶段复核.md)及[五分钟真机验收](docs/五分钟真机验收.md)核对。

## 0.1.6 声音去哪了

已确认的行级问题在输出旁显示感叹号。打开可读原因与下一步，并可直接关闭。想换设备时继续用原输出菜单，AppMixer 不代选设备。设备名和「不可用」表示当前 AppMixer 清单里的可选状态。系统权限未知与用户在 AppMixer 内不启用分别说明。普通等待、切换和处理中不增加故障图标。实际焦点与音频测试仍见[阶段复核](docs/阶段复核.md)。
