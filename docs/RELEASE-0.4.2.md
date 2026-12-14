# MixGlide 0.4.2 · Build 59

- 修复 AirPods 等设备在调音面板中只显示横线、缺少音量滑块的问题。切换输出设备时，旧的拖动操作不会改变新设备的音量。
- 「经典喇叭」菜单栏图标会随当前输出音量和静音状态变化。悬停可查看音量。
- 在面板的「…」菜单中直接检查更新。发现新版后，原位置会显示版本号。悬浮窗也可以从这里切换「始终置顶」。
- 按 ⌘Z 撤销上一次应用音量、静音或场景调整。胶囊布局下，开启实时电平后可在「设置 → 外观」选择电平样式。

适用于 Apple 芯片 Mac，最低系统版本为 macOS 26。使用 0.4.0 或 0.4.1 的用户可在「设置 → 通用 → 软件更新」中检查更新。

---

- Restored the missing volume slider for AirPods and other devices with per-channel volume controls. Switching outputs invalidates a drag started on the previous device.
- The Classic Speaker menu bar icon follows the current output volume and mute state. Hover to see the level.
- Check for updates from the mixer’s **…** menu. When an update is available, the same item shows the new version. The floating window also offers **Always on Top** in this menu.
- Press ⌘Z to undo the last app volume, mute or scene change. In Capsule layout, enable Live Levels and choose a level style in **Settings → Appearance**.

Requires an Apple silicon Mac running macOS 26 or later. On 0.4.0 or 0.4.1, check for updates in Settings → General → Software Update.
