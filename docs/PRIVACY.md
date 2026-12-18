# MixGlide 隐私政策

更新于 2026 年 12 月 17 日，适用于 macOS 版 MixGlide。

## 音频留在你的 Mac 上

MixGlide 读取可用音频输出、应用标识和播放状态来显示面板。调节应用音量、静音、分配输出、启用软件音量或查看实时电平时，MixGlide 通过 macOS 的系统音频接口在内存中处理音频。软件音量涉及所选设备的输出。实时电平默认关闭，开关状态保存在本机。开启后，仅在音量面板打开时监测符合条件的应用的电平。MixGlide 不采集麦克风音频，不保存录音，不上传音频。

麦克风控制和静音快捷键默认关闭。显示控制或使用快捷键时，MixGlide 读取系统输入设备名称、标识及可用的音量和静音属性。只有用户操作才会更改系统默认输入、输入音量或设备静音状态。双工设备路由会检查输入流格式及禁用状态，以隔离物理输入。

网页音频可能由共享进程播放。MixGlide 在本机核对该进程与所属应用的关系，不读取标签页标题、网址或网页内容。

仅在需要相应功能时按系统提示授权。菜单栏图标左上角的圆点表示 MixGlide 仍持有音频会话，包括暂时等待设备恢复或尚未确认已释放的会话。圆点不表示正在录制文件或一定有声音。

通过菜单栏或快捷键切换未置顶的悬浮窗时，MixGlide 在本机检查前方窗口的层级、透明度和边界，用于判断遮挡。此检查不截屏，不保存或上传窗口信息。

## 保留哪些设置

应用的本地偏好可以包含应用和设备的标识与名称、应用路径、音量与静音设置、输出分配、设备记忆、场景、收藏顺序、手动排序、忽略列表、外观和快捷键偏好。它们保留在本机，供以后恢复配置。MixGlide 不要求账号，不跟踪用户，也不上传这些设置。

手动排列普通应用时，MixGlide 在本机保存该组应用的标识和顺序，以便应用退出后恢复位置。仅因播放而新出现的应用不会自动写入排序偏好。在面板右上角「…」菜单中选择「恢复默认排序」可清除两组手动排序。

「设置 → 通用 → 复制诊断信息」只在你选择时把版本、处理状态、路由统计、默认和指定输出的连接类型、声道数、采样率、兼容性状态、失败阶段、错误码和重试状态复制到系统剪贴板，不含音频、应用名称、设备名称或标识符。是否分享由你决定。macOS 可能在本机系统日志中记录音频格式或操作错误，MixGlide 不上传这些日志。

## 软件更新

支持应用内更新的分发版使用 Sparkle 向 GitHub Pages 请求更新清单，下载由 GitHub Releases 提供。手动检查或同意自动检查后，GitHub 及其分发服务会收到网络请求所需的 IP 地址、MixGlide 和 Sparkle 版本等信息。更新请求不包含音频、应用列表、音量设置或诊断摘要。系统信息统计已关闭。

你可以在「设置 → 通用 → 软件更新」关闭自动检查。检查偏好、上次检查时间和跳过的版本保存在本机。安装前由你确认。本机测试版和已发布的 0.3.0 预览版不会主动检查更新。点击 GitHub 链接会在浏览器中打开相应网页。

## 关闭和清除

- 从「…」暂停应用调音并关闭实时电平。若启用了软件音量，请在设备菜单中关闭它。也可直接退出 MixGlide。恢复原声后音量可能变大。
- 在「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」中撤销权限。撤销权限后，已保存的音量设置仍然保留。
- 在「设置 → 应用」中移除应用配置、设备记忆或忽略记录。在「音量场景」中删除不再需要的场景。外观等其余偏好保留在本机，直至更改或移除应用数据。登录项可在系统设置中单独管理。

## Local processing and storage

Updated December 13, 2026 for MixGlide on macOS.

MixGlide reads output devices, app identities and playback activity to display its mixer. When you use per-app volume, mute, routing, software volume or live levels, the app processes system audio in memory. Software volume covers the selected output. Live levels are off by default. MixGlide saves your choice locally and monitors levels for eligible apps only while the mixer panel is open. MixGlide never captures microphone audio, saves recordings or uploads audio.

Microphone controls and the mute shortcut are off by default. Showing the controls or using the shortcut reads system input device names, identifiers and available volume and mute properties. Only user actions change the default input, input volume or device mute. Duplex routing checks input formats and stream enablement to isolate the physical input.

For shared web audio processes, MixGlide checks the host app locally. It does not read tab titles, URLs or page contents.

The dot beside the menu bar icon indicates that an audio session is still held. This includes sessions waiting for a device or pending release. A session can be silent.

MixGlide stores preferences locally, including app and device identifiers and names, app paths, volume and mute settings, routing, per-device memory, scenes, favorites, ignored apps, appearance and shortcut preferences. It requires no account, does not track you and does not upload your preferences.

When you reorder apps outside Favorites, MixGlide saves the identifiers and order of apps in that group locally. Apps that appear during playback aren’t automatically added to the saved order. Choose **… → Restore Default Order** in the mixer header to clear the manual order for both groups.

Choosing **Settings → General → Copy Diagnostics** places the version, processing status, route counts, transport types, channel counts, sample rates and compatibility of default and selected outputs, failure stages, error codes and retry status on the system clipboard. The summary excludes audio, app and device names, and their identifiers. You decide whether to share it. macOS may retain local logs of audio formats and errors. MixGlide does not upload those logs.

When you toggle an unpinned floating mixer, MixGlide checks window levels, opacity and bounds locally to detect overlap. This check captures no images and stores or transmits no window information.

## Software updates

In supported releases, Sparkle requests the update feed from GitHub Pages and downloads updates from GitHub Releases. When you check manually or opt into automatic checks, GitHub and its delivery services receive your IP address and request details including the MixGlide and Sparkle versions. System profiling is off. Update requests exclude audio, app lists, sound settings and diagnostics.

Turn off automatic checks in **Settings → General → Software Update**. Your update preferences, last check time and skipped versions stay on this Mac. You choose when to install. Local test builds and the published 0.3.0 preview do not check for updates. GitHub links open in your browser.

## Stopping processing and removing data

Pause app processing and turn off live levels in the “…” menu. Turn off software volume from the device menu if enabled. Quitting also stops processing. Original playback may be louder. You can revoke system audio access in **System Settings → Privacy & Security → Screen & System Audio Recording**. This leaves saved settings intact.

Remove app settings, device memories and ignored entries in **Settings → Apps**. Delete saved scenes in **Volume Scenes**. Other local preferences remain until you change them or remove app data. Manage login items separately in System Settings.
