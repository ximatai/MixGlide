# MixGlide 上架核对清单

2026 年 12 月 12 日 · macOS · 0.2.1 Build 53 · 本机验证阶段

## 名称与标识

应用包、窗口、菜单、权限提示和两种语言的显示名统一为 **MixGlide**。本机选用 `com.aruistar.mixglide`，沿用当前开发者团队已有的命名空间。正式注册状态仍需在开发者后台核对。AppMixer 仅用于区分旧版、本机升级和历史记录。

| 语言 | 商店名称草案 | 副标题草案 |
| --- | --- | --- |
| 简体中文 | MixGlide - 应用音量控制 | 独立调节音量与音频输出设备 |
| English | MixGlide – Volume Mixer | Per-App Volume & Audio Routing |

[Apple 元数据说明](https://developer.apple.com/help/app-store-connect/reference/app-information/app-information/)规定名称和副标题分别最多 30 个字符。以上草案按此限制检查过。正式名称仍须以 [App Store Connect 创建记录](https://developer.apple.com/help/app-store-connect/create-an-app-record/add-a-new-app/)时的结果为准。

1. 在中国大陆、美国、英国、日本、德国的 [Mac 应用公开检索](https://itunes.apple.com/search?term=mixglide&entity=macSoftware&country=us&limit=50)中未发现同名产品。在已连接的 App Store Connect 团队中没有查到同名应用或同名标识。上述只读检查无法查看其他团队未发布的记录。
2. [USPTO](https://tmsearch.uspto.gov/) 和 [WIPO](https://branddb.wipo.int/en/) 的 MixGlide 文字初筛没有返回匹配项。[中国商标网](https://sbj.cnipa.gov.cn/sbj/sbcx/)本次访问失败。WIPO 第 9 类近似检索持续处于加载状态，页面中的全库记录不算命中结果。[TMview](https://www.euipo.europa.eu/en/trade-marks/before-applying/availability) 本次也未能打开。未完成近似、图形、在先使用和各地区权利状态的排查。
3. 已有面向 Mac 和 Windows 的 DJ 编排工具 [GlideMix](https://glidemix.com/)。它使用相同两个英文词且顺序相反，属于相邻的软件领域。正式投入推广前，按[近似与混淆判断](https://www.uspto.gov/trademarks/search/likelihood-confusion)复核文字、近似读音和目标地区的软件类别。记录仅供筛选，不构成注册或法律许可。

## 构建与审核

[MixGlide CI](XCODE-CLOUD.md) 负责日常编译和离线回归。当前只配置了 Xcode Cloud 的 macOS Build 动作。开发团队签名归档、商店记录和 TestFlight 分发仍需单独核对。

在仓库根目录执行以下两条命令。前者构建本机内测包并运行只读验收，后者单独归档 Xcode 的 Release 方案。二者都采用本机 ad-hoc 签名。

```sh
./scripts/build-beta.sh --live-readonly
./scripts/check-archive.sh
```

如已在本机配置 Apple Development 证书，可把团队标识填入本机的 `DEVELOPMENT_TEAM` 环境变量，运行以下命令复核开发签名。

```sh
./scripts/check-archive.sh --development "$DEVELOPMENT_TEAM"
```

该命令在独立目录生成 Release 归档，核对开发签名、团队、Hardened Runtime、沙盒和调试权限。团队只传给本次构建，不修改工程，不请求自动更新签名配置，也不上传归档。开发签名用于本机验证，仍需单独完成分发签名与 TestFlight 验证。

- `MixGlide.xcodeproj` 的共享方案面向 Apple Silicon 和 macOS 26+。Release 不定义 `LOCAL_BETA`，不提供截图、偏好导入、本机音频清单和自测入口。不要上传 `build-beta.sh` 生成的 ZIP 或本地 ad-hoc 归档。
- 应用图标由 Xcode 编译 [AppIcon.icon](../Resources/AppIcon.icon/icon.json)。归档前按[图标验收步骤](design/MixGlide.md)检查默认、深色、透明和着色外观。设计预览图只用于复核。
- `scripts/audit-bundle.py` 检查身份、图标、双语资源、签名权限、隐私清单、已知旧接口符号和编译模式。可用 `python3 scripts/audit-bundle.py /path/to/MixGlide.app` 再检查待交付应用。静态筛查的范围有限，最终要在 Xcode Organizer 进行验证。
- [审核指南](https://developer.apple.com/app-store/review/guidelines/) 2.4.5、2.5.1、2.5.14、5.1.1 涉及 Mac 沙盒、公开接口、用户同意与隐私说明。音频进程归属只用公开接口，无法确认的 WebKit 进程不自动归给 Safari。实际兼容性以真机播放为准。
- 工程启用 [App Sandbox](https://developer.apple.com/documentation/xcode/configuring-the-macos-app-sandbox) 和 Hardened Runtime，声明 [Audio Input](https://developer.apple.com/documentation/BundleResources/Entitlements/com.apple.security.device.audio-input) 能力以支持 Core Audio。该能力范围较广。应用仅创建系统音频 tap，不打开麦克风输入。正式签名后要验证是否可进一步收窄权限，以及是否出现意外的麦克风授权提示。
- 依据 [Core Audio taps](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps) 使用 `NSAudioCaptureUsageDescription`。应用调音在用户确认后开启。软件音量和实时电平由用户分别开启。菜单栏圆点和辅助功能值反映音频会话是否仍被持有。
- [隐私清单](../Resources/PrivacyInfo.xcprivacy)使用 [CA92.1](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitypereasons) 说明本应用专用的偏好读写。只有独立本机工具会在旧版退出后读取旧偏好。商店版不会读取 AppMixer 的偏好域。

## 正式交付前

1. 完成目标地区名称和图标复核，确认团队、Bundle ID 与商店名后再注册、创建应用。当前没有订阅、内购商品或购买限制。若采用免费试用加一次性解锁，另行设计 StoreKit 购买、恢复和退款后的行为，避免在播放期间突然恢复原声。
2. 确定支持联系方式和公开网址。发布[中英文隐私政策](PRIVACY.md)，在 App Store Connect 填入可公开访问的隐私政策和支持 URL。核对[数据收集问卷](https://developer.apple.com/help/app-store-connect/manage-app-information/manage-app-privacy/)、分级、出口合规、定价及目标地区的附加要求。
3. 使用正式团队签名归档，在最低支持版本和当前版本上完成首次允许、拒绝、撤销、重新授权、退出恢复及[双音源真机验收](五分钟真机验收.md)。核对 Safari、Chrome、其他 WebKit 宿主、软件音量、睡眠恢复、双设备、快捷键、登录项和 VoiceOver。验证无关麦克风桥接程序继续可用。
4. 核对商店截图只展示可交付的功能和获授权的素材。给审核人员提供复现步骤，写明应用位于菜单栏，如何从低音量开始、为什么需要系统音频权限、如何暂停和退出。测试音源和测试工具独立于商店包。
5. 完成签名归档的 Validate App 和 TestFlight 验收，再决定何时提交审核。没有在此项目里保存团队凭据。

## 审核备注草案

以下说明适用于当前无付费限制的构建。签名验证完成后，根据实际送审版本更新。

MixGlide runs in the Mac menu bar. Look for the two offset sliders. No account, additional driver or helper installation is needed. Start with a low physical volume and an output-only stereo device such as the built-in speakers. Play audio in two local apps, open MixGlide, choose **Enable app processing** and confirm **Start processing**. Lower the volume for one app. Only that app should get quieter. macOS may request System Audio Recording access when the first audio session starts.

The app uses Core Audio process taps for playback adjustments and optional live levels. Software volume applies to an eligible output when the user explicitly enables it. Audio stays in memory. The app does not use a microphone or save or transmit recordings. A dot next to the menu bar sliders indicates a held audio session. See **Settings → General → Privacy Policy** for details. Stop playback before turning off processing or quitting because the original playback level may be louder.
