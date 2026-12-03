# AppMixer 0.1.3 — local engineering preview

独立实现的 Apple Silicon / macOS 26+ 菜单栏音频工具。原生 A / Compact 面板：每应用一行，图标与名称、180 pt 音量滑块、地区感知百分比、独立静音、单输出原生菜单。英语回退与简体中文随 macOS 应用语言选择，没有自造语言切换。

**这是一份可构建、可启动的工程预览，不是已通过真实两应用音频验收的日用版本。** 本轮未授予系统音频录制权限，未实际接管任何应用；不能把单测、合成源或成功构建当成声音已生效。实际菜单面板检查还被 Computer Use 的 AppMixer 访问确认阻塞。

## 本机交付

下列路径均相对于项目根目录。

- 源码：`Sources/`，可选本地测试音源：`Tools/ToneSource.swift`
- 本地程序：`build/AppMixer.app`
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

1. 打开 `build/AppMixer.app`，点菜单栏滑块图标。建议先用 Tone A / Tone B，而不是调整机器上已有的音频工具。
2. 播放两份音源，把 A 改成 25%、B 改成 75%。首次修改弹出 AppMixer 的说明，选“开始处理”，再由本人决定 macOS 的**系统音频录制权限**。系统设置入口通常是“隐私与安全性 → 屏幕与系统音频录制”。只需要系统音频，不需要屏幕画面或麦克风。
3. AppMixer 使用 tap 在内存中读取被调整应用的输出、缩放并送至一个输出；不保存音频、不上传、不采集麦克风。授权拒绝时设置可能已保存，但未生效状态必须单独看；授权后按系统提示退出重开，再手动重试。
4. 分别静音 A/B，确认互不影响；解除静音应回到 25%/75%。右击应用行“恢复默认”后释放该应用的接管。右击标题可暂停、重试或退出；面板支持 Command-Q。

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

## 0.1.3 面板操作

- 可在应用行菜单固定或取消固定。固定按 Bundle ID 单独保存在本机，退出应用或重启 AppMixer 后仍可见；只固定不会接管音频。
- 行菜单的“重置音量”设为 100% 并取消静音，保留原输出选择。已选设备断开仍等待同一 UID。“恢复默认”还是单独的完整重置。
- 通过面板标题菜单复制诊断。剪贴板只有版本、启用与授权状态，以及路由相关计数。系统授权显示未知，应用内明确不启用单独记为拒绝。
- 当前验证范围和键盘/VoiceOver 人工清单见[功能迭代路线图](docs/功能迭代路线图.md#013-验收)。

阶段复核与跟进规则见[复核记录](docs/阶段复核.md)。
