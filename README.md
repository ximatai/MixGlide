<p align="center"><img src="docs/images/MixGlide.png" width="108" alt="MixGlide app icon"></p>

<h1 align="center">MixGlide</h1>
<p align="center">Control the volume and output of individual Mac apps from the menu bar.</p>
<p align="center">
  <a href="https://github.com/ximatai/MixGlide/actions/workflows/ci.yml"><img alt="MixGlide CI" src="https://github.com/ximatai/MixGlide/actions/workflows/ci.yml/badge.svg?branch=main"></a>
  · macOS 26+ · Apple Silicon · <a href="LICENSE">GPL-3.0-only</a>
</p>
<p align="center">English · <a href="README.zh-CN.md">简体中文</a> · <a href="https://github.com/ximatai/MixGlide/releases">Releases</a> · <a href="docs/PRIVACY.md#local-processing-and-storage">Privacy</a></p>

Turn down a browser without interrupting your music. Send one player to a different stereo output. Save a mix for your next session. MixGlide is free and open source, built with Swift, SwiftUI and Core Audio. It needs no account, extra audio driver or system extension.

| Capsule | Classic |
| :---: | :---: |
| ![Dark capsule layout with three sample apps and live level meters](docs/images/capsule-en.png) | ![Light classic layout with individual volume sliders and mute buttons](docs/images/classic-en.png) |

*Panel previews use simulated apps and levels. Both layouts support light and dark appearance.*

## Get started

[0.4.0 (build 57) release notes](docs/RELEASE-0.4.0.md) · Current public download below.

**[Download MixGlide 0.3.0 for Apple Silicon](https://github.com/ximatai/MixGlide/releases/download/v0.3.0/MixGlide-0.3.0-arm64.dmg)** · [Preview notes and checksums](https://github.com/ximatai/MixGlide/releases/tag/v0.3.0)

This public preview requires macOS 26 or later. The app and disk image are signed with Developer ID and notarized by Apple. Quit any running copy, open the DMG and drag MixGlide to Applications. You can also [build from source](#build-from-source).

**Updates.** The published 0.3.0 preview requires one manual upgrade to a release with the updater. In supported releases, use **Settings → General → Software Update** to check manually or opt into daily checks. An accent dot on **…** in the mixer signals a new version. Choose when to install and restart. A restart briefly interrupts processing and can restore louder audio. Local test builds only link to GitHub Releases.

1. Open MixGlide and click its menu bar icon (Dual Sliders by default). Play something at a low listening level.
2. Drag an app row left or right. Confirm **Start processing** if prompted. macOS may request **System Audio Recording** access. If it asks you to reopen MixGlide, relaunch the same copy.
3. Click an app icon in Capsule to mute it, or use the speaker button in Classic. Click a percentage to enter a value from 0 to 100.

Audio processing starts disabled on first use. A dot by the menu bar icon means MixGlide is holding an audio session. Audio stays in memory on your Mac. MixGlide does not use the microphone, store recordings or upload audio. [Privacy details](docs/PRIVACY.md#local-processing-and-storage)

## Everyday controls

| To… | Use |
| --- | --- |
| Keep the mixer visible | Choose **… → Switch to Floating Window**. Drag the top grip, click the pin to toggle Always on Top, or use the rightmost button to return to the menu bar. When an unpinned mixer is obscured by an ordinary window, use the menu bar icon or shortcut to bring it forward. Use it again to close. Reopening restores the mode, position and pin preference. |
| Customize the panel shortcut | In Settings → General, click the pencil, press a new combination and enable the switch. The default is ⌃⇧⌘M. Press Esc to cancel recording. |
| Adjust one app quickly | In Capsule, scroll over its row. Hold Option to scroll a long list. |
| Route an app or remember a level per output | Hover over the row and click **…** or its output name. Choose an eligible device or **Follow System**. |
| Favorite or ignore an app | Choose **Add to Favorites** from the row menu to keep the app at the top and preset volume and mute while it’s closed. Removing a favorite preserves its volume. Manage favorites and ignored apps in **Settings → Apps**. |
| Switch between mixes | Open **… → Volume Scenes** in the header. Preview the changes before applying them. |
| Change the menu bar icon | In **Settings → Appearance → Menu Bar Icon**, choose Dual Sliders, Mixing Console, Sound Wave or Classic Speaker. The dot indicates system audio use. |
| Change the accent color | MixGlide follows the macOS accent color by default. Pick one of six presets under **Settings → Appearance → Accent Color** to customize sliders, selections and live levels in both layouts. |
| Show live levels | Enable **Live Levels** in the header menu or under **Settings → Appearance**. Both show **Level Style** only when Live Levels is on in Capsule layout. Live Levels is off by default. MixGlide remembers the switch, style and color across launches and monitors levels only while the mixer panel is open. The horizontal fill shows the volume setting. Classic layout shows a meter beside each eligible app icon. |
| Control a fixed-level display | Play audio through the display from an app with no individual adjustments in MixGlide. Enable software volume in the header. |

**Before pausing, quitting or switching off software volume, lower the physical output level.** The original audio can return at a higher volume.

## Compatibility

- **Browsers.** Tabs share one app volume. MixGlide checks the host of shared WebKit audio services using an optional, undocumented macOS function. It can stop working after a system update. If the host cannot be confirmed, use the player’s volume control. See **… → About Web Audio** when available.
- **Devices.** Per-app routing requires a verified output-only stereo path. Duplex devices, AirPlay and aggregate devices are outside the current routing scope. The system output menu can list additional devices.
- **Disconnections.** MixGlide waits for a selected output to return. macOS may still redirect original audio during a device or process change. Verify the destination before resuming sensitive playback.

## Build from source

Use Apple Silicon, macOS 26 or later and Xcode 27.1 or later. The layered icon requires the newer Xcode toolchain. Xcode downloads the pinned [Sparkle](https://sparkle-project.org/) package on the first build.

```sh
git clone https://github.com/ximatai/MixGlide.git
cd MixGlide
./scripts/build.sh
open build/MixGlide.app
```

This builds an ad hoc signed local beta with diagnostic commands. For the regular app, open `MixGlide.xcodeproj` and select the shared MixGlide scheme. The release archive excludes local review commands.

## Development

- [Contributing and tests](CONTRIBUTING.md) · [Architecture](docs/ARCHITECTURE.md) · [Validation](docs/VALIDATION.md)
- [Release process](docs/RELEASE.md) · [Report a problem](https://github.com/ximatai/MixGlide/issues/new) · [中文验收指南](docs/BETA-0.3.0.md)

MixGlide is licensed under the [GNU General Public License, version 3 only](LICENSE).
