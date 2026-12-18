# MixGlide 0.6.0 · Build 62

- 在面板右上角的「…」菜单中开启「显示麦克风控制」，即可选择系统默认输入，调节设备支持的输入音量和静音。MixGlide 不采集麦克风音频。
- 在「设置 → 通用」中可启用 ⌃⌥⌘M，直接切换默认输入设备的原生静音。浮层会显示确认结果。使用其他输入设备的应用不受影响。
- 在经典和胶囊布局中，鼠标滚轮和触控板现在都可以调节系统输出和麦克风滑条。应用行仍支持滚动调音。
- 改进蓝牙耳机连接和重试。对于部分具有单声道输入和立体声输出的蓝牙及 USB 设备，MixGlide 会自动检查能否隔离麦克风输入。无法确认隔离时会暂停该路调音。单声道通话模式仍不支持应用调音。
- 「设置 → 通用 → 复制诊断信息」增加设备连接类型、音频格式、失败阶段和重试状态，不包含音频、应用名、设备名或标识符。

适用于搭载 Apple 芯片并运行 macOS 26 或更高版本的 Mac。

---

- Choose Show microphone controls from the mixer’s “…” menu to select the default system input and adjust supported input volume and mute controls. MixGlide does not capture microphone audio.
- Enable ⌃⌥⌘M in Settings → General to toggle native mute on the default input. A floating indicator shows the result. Apps using other inputs are unaffected.
- Scroll over the system output and microphone sliders with a mouse or trackpad in Classic and Capsule layouts. Scrolling over app rows still adjusts individual apps.
- Improved Bluetooth connection handling and retries. MixGlide now checks whether it can isolate the microphone on compatible Bluetooth and USB devices with mono input and stereo output. Mixing pauses on that route if isolation cannot be confirmed. Mono call modes still do not support per-app mixing.
- Copy Diagnostics in Settings → General now includes connection types, audio formats, failure stages and retry status. The summary excludes audio, app and device names, and their identifiers.

Requires an Apple silicon Mac running macOS 26 or later.
