#!/bin/zsh
set -euo pipefail

cd "$(dirname "$0")/../.."
out="$PWD/build/design-compact"
mkdir -p "$out"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/mixglide-design.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
host="$scratch/DesignPreview.app/Contents"
mkdir -p "$host/MacOS" "$host/Resources"

cat > "$host/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.mixglide.design-preview</string>
<key>CFBundleExecutable</key><string>DesignPreview</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST

if [[ "${1:-}" == --system-output-review ]]; then
  if (( $# != 2 )); then
    printf 'Usage: %s --system-output-review <baseline-commit>\n' "$0" >&2
    exit 2
  fi
  baseline="$(git rev-parse --verify "$2^{commit}")"
  "$0" --system-output-capture "$out/system-output-before" "$baseline"
  "$0" --system-output-capture "$out/system-output-after" "" "$out/system-output-before"
  exit 0
fi

if [[ "${1:-}" == --ui-review ]]; then
  if (( $# != 2 )); then
    printf 'Usage: %s --ui-review <baseline-commit>\n' "$0" >&2
    exit 2
  fi
  baseline="$(git rev-parse --verify "$2^{commit}")"
  "$0" --review-capture "$out/review-before" "$baseline"
  "$0" --review-capture "$out/review-after" "" "$out/review-before"
  exit 0
fi

if [[ "${1:-}" == --readme || "${1:-}" == --meters || "${1:-}" == --volume || "${1:-}" == --first-click || "${1:-}" == --production || "${1:-}" == --scenes || "${1:-}" == --activity || "${1:-}" == --review-capture || "${1:-}" == --system-output-capture || "${1:-}" == --issue-review || "${1:-}" == --settings || "${1:-}" == --experience ]]; then
  version="$(plutil -extract CFBundleShortVersionString raw -o - Info.plist)"
  /usr/libexec/PlistBuddy -c "Add :CFBundleShortVersionString string $version" "$host/Info.plist"
  buildNumber="$(plutil -extract CFBundleVersion raw -o - Info.plist)"
  /usr/libexec/PlistBuddy -c "Add :CFBundleVersion string $buildNumber" "$host/Info.plist"
  if [[ "$1" == --settings || "$1" == --experience || "$1" == --production ]]; then
    xcrun actool --output-format human-readable-text --warnings --notices --platform macosx \
      --minimum-deployment-target 26.0 --target-device mac --app-icon AppIcon \
      --compile "$host/Resources" --output-partial-info-plist "$scratch/icon.plist" Resources/AppIcon.icon
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$host/Info.plist"
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconName string AppIcon" "$host/Info.plist"
  fi
  ref="${3:-}"
  python3 - "$scratch" "$ref" "$1" <<'EXTRACT'
from pathlib import Path
import subprocess
import sys

def production(path):
    if sys.argv[2]:
        return subprocess.check_output(["git", "show", f"{sys.argv[2]}:{path}"], text=True)
    return Path(path).read_text()

entry = "Sources/MixGlide.swift"
if sys.argv[2] and subprocess.run(["git", "cat-file", "-e", f"{sys.argv[2]}:{entry}"], capture_output=True).returncode:
    entry = "Sources/AppMixer.swift"
source = production(entry)
panel, marker, _ = source.partition("@MainActor final class AppDelegate")
assert marker, "Cannot locate the production panel boundary"
if "struct MixerPanel:" not in panel:
    panel = production("Sources/MixerPanel.swift") + "\n" + production("Sources/AppRow.swift")
# Older rows predate the required ramp argument. Only adapt the extracted baseline.
if sys.argv[2]:
    panel = panel.replace("CapsuleWheel(model: model, rows: rows,", "MixerVolumeWheel(model: model, rows: rows, layout: .capsule,")
    panel = panel.replace("CapsuleLevel(style:", "CapsuleLevel(ramp: ThemeColor.system.ramp(in: .light), style:")
# Feed only the pointer state into the extracted production row.
panel = panel.replace("private var panelWidth: CGFloat { model.appearance.layout.panelWidth }",
                      "private var previewWidth: CGFloat?\n    private var panelWidth: CGFloat { previewWidth ?? model.appearance.layout.panelWidth }")
panel = panel.replace("private var hovered: Bool { pointerInside }",
                      "private var hovered: Bool { model.previewHoveredID.map { $0 == app.id } ?? pointerInside }")
panel = panel.replace("menuHovered ? 1 : 0.72", "(menuHovered || model.previewHoveredID == app.id) ? 1 : 0.72")
# cacheDisplay skips the standalone icon's Core Animation layer. Draw it
# into the offscreen bitmap without changing the live view's rendering.
icon = "Image(nsImage: NSApplication.shared.applicationIconImage)"
if icon in panel:
    image, rest = panel.split(icon, 1)
    panel = image + icon + rest.replace(".accessibilityHidden(true)", ".drawingGroup().accessibilityHidden(true)", 1)
# A detached NSMenuButton can take the inactive light appearance even on a dark card.
# Use the same SF Symbol label with the host's current color in the documentation preview.
if sys.argv[3] == "--readme":
    panel = panel.replace('Image(systemName: "ellipsis")', 'Image(systemName: "ellipsis").foregroundStyle(Color.primary).drawingGroup()', 1)
# Seed isolated draft or system output state into the production views.
output_fixture = "_systemOutput = StateObject(wrappedValue: previewSystemOutput)" if "@StateObject private var systemOutput" in panel else ""
if "var systemInput: SystemOutputModel" in panel:
    output_fixture += "\n        _systemInput = ObservedObject(wrappedValue: SystemOutputModel(backend: PreviewSystemOutputBackend(reading: nil)))"
if "var updates: UpdateController" in panel:
    output_fixture += "\n        _updates = ObservedObject(wrappedValue: previewUpdates)"
panel += """
extension MixerPanel {
    init(previewModel: MixerModel, width: CGFloat, draft: MixerVolumeDraft?, previewSystemOutput: SystemOutputModel,
         previewUpdates: UpdateController = UpdateController()) {
        _model = ObservedObject(wrappedValue: previewModel)
        previewWidth = width == previewModel.appearance.layout.panelWidth ? nil : width
        _volumeDraft = State(initialValue: draft)
        INJECT_SYSTEM_OUTPUT
    }
}
""".replace("INJECT_SYSTEM_OUTPUT", output_fixture)
popup_args = ", retry: {}" if "let retry: (() -> Void)?" in panel else ""
panel += """
extension MixerPanel {
    static func previewIssuePopover(detail: String) -> some View {
        MixerIssuePopover(title: L10n.text("Audio safety warning"), detail: detail RETRY, close: {})
    }
}
""".replace(" RETRY", popup_args)
if "let context: String?" in panel:
    panel = panel.replace('title: L10n.text("Audio safety warning"), detail: detail', 'title: L10n.text("Audio safety warning"), context: (Bundle.main.preferredLocalizations.first == "zh-Hans" ? "音乐 · Mac mini 扬声器" : "Music · Mac mini Speakers"), detail: detail')
if "let summary: String?" in panel:
    panel = panel.replace("detail: detail, retry: {}", 'detail: detail, summary: L10n.text("Processing paused. Original audio was requested to mute, but silence is not confirmed."), retry: {}')
if "private var appActions:" in panel:
    panel += """
extension MixerPanel {
    func previewMenu(for app: AudioApp?) -> NSMenu {
        if let app {
            let row = AppRow(model: model, app: app, compact: true, audioStreamActive: false,
                             keyboardSelected: false, focusedControl: $focusedControl, volumeDraft: .constant(nil),
                             dragRowsFrozen: false, onTogglePin: {}, onEditingVolume: { _ in })
            return row.previewMenu()
        }
        return NSHostingMenu(rootView: headerActions)
    }
}
extension AppRow {
    func previewMenu() -> NSMenu { NSHostingMenu(rootView: appActions) }
}
"""
else:
    panel += "extension MixerPanel { func previewMenu(for app: AudioApp?) -> NSMenu { NSMenu() } }"
scratch = Path(sys.argv[1])
(scratch / "ProductionPanel.swift").write_text(panel)
# The earlier baseline may not yet contain a system row. Its panel won't use the fallback view.
output_view = "Sources/SystemOutputView.swift"
if sys.argv[2]:
    check = subprocess.run(["git", "cat-file", "-e", f"{sys.argv[2]}:{output_view}"], capture_output=True)
    output_source = production(output_view) if check.returncode == 0 else Path(output_view).read_text()
else:
    output_source = production(output_view)
if "private var hoverArea" in output_source:
    live_drag = "func trackVolume(" in output_source
    hover_checks = """
@MainActor private final class PreviewHoverWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isVisible: Bool { true }
}

extension SystemOutputView {
    static func verifyPreviewHover() throws {
        let window = PreviewHoverWindow(contentRect: NSRect(x: 0, y: 0, width: 180, height: 60),
                                        styleMask: [.titled], backing: .buffered, defer: true)
        let slider = SystemVolumeControl(frame: NSRect(x: 14, y: 12, width: 124, height: 24))
        guard let content = window.contentView else { throw NSError(domain: "PreviewWindow", code: 1) }
        content.addSubview(slider)
        let token = SystemOutputToken(identity: UUID())
        slider.update(volume: 0.4, token: token, cancellationRevision: .constant(0), enabled: true) { SUBMIT_ARGS in
            fatalError("Pointer enter or exit must not commit a system volume change.")
        }
        DRAG_CHECK
        slider.updateTrackingAreas()
        let center = NSPoint(x: 50, y: 22)
        guard content.hitTest(content.convert(center, to: nil)) === slider,
              slider.trackingAreas.contains(where: { $0.options.contains(.mouseEnteredAndExited) }),
              let enter = NSEvent.enterExitEvent(with: .mouseEntered, location: center, modifierFlags: [],
                                                timestamp: 0, windowNumber: window.windowNumber,
                                                context: nil, eventNumber: 1, trackingNumber: 0, userData: nil),
              let exit = NSEvent.enterExitEvent(with: .mouseExited, location: .zero, modifierFlags: [],
                                               timestamp: 1, windowNumber: window.windowNumber,
                                               context: nil, eventNumber: 2, trackingNumber: 0, userData: nil)
        else { throw NSError(domain: "PreviewHoverHitTest", code: 2) }
        slider.mouseEntered(with: enter)
        guard slider.layer?.backgroundColor != nil else { throw NSError(domain: "PreviewHoverEnter", code: 3) }
        slider.mouseExited(with: exit)
        guard slider.layer?.backgroundColor == nil else { throw NSError(domain: "PreviewHoverExit", code: 4) }
        slider.update(volume: 0.4, token: token, cancellationRevision: .constant(0), enabled: false) { SUBMIT_ARGS in
            fatalError("Disabled slider must not commit.")
        }
        slider.mouseEntered(with: enter)
        guard slider.layer?.backgroundColor == nil else { throw NSError(domain: "PreviewHoverDisabled", code: 5) }
        print("PASS: native slider hit target and synthetic NSEvent pointer entry, exit, disabled guard without writes")
    }
}
"""
    output_source += hover_checks.replace("SUBMIT_ARGS", "_, _, _" if live_drag else "_, _").replace(
        "DRAG_CHECK", "verifyVolumeDrag(in: content)" if live_drag else "")
    if live_drag:
        output_source += Path("Tests/SystemSliderChecks.swift").read_text()
else:
    output_source += """
extension SystemOutputView {
    static func verifyPreviewHover() throws { throw NSError(domain: "No native hover in baseline", code: 1) }
}
"""
(scratch / "ProductionSystemOutputView.swift").write_text(output_source)
scenes = Path("Sources/VolumeScenes.swift").read_text()
projection, marker, _ = scenes.partition("struct VolumeSceneUndo:")
assert marker, "Cannot locate the production scene presentation boundary"
(scratch / "SceneProjection.swift").write_text(projection)
views = production("Sources/VolumeSceneViews.swift")
views += """
extension VolumeScenesView {
    init(previewModel: MixerModel, name: String, appIDs: Set<String>, expanded: Bool) {
        _model = ObservedObject(wrappedValue: previewModel)
        _page = State(initialValue: .create)
        _name = State(initialValue: name)
        _selectedAppIDs = State(initialValue: appIDs)
    }

    init(previewModel: MixerModel, scene: VolumeScene, plan: VolumeScenePreview) {
        _model = ObservedObject(wrappedValue: previewModel)
        _page = State(initialValue: .review(scene, plan))
    }
}
"""
if "var showAll =" in views:
    views = views.replace("_name = State(initialValue: name)", "_name = State(initialValue: name)\n        _showAll = State(initialValue: expanded)")
(scratch / "ProductionSceneView.swift").write_text(views)
EXTRACT
  catalog=Resources/Localizable.xcstrings
  if [[ -n "$ref" ]]; then
    catalog="$scratch/Localizable.xcstrings"
    git show "$ref:Resources/Localizable.xcstrings" > "$catalog"
  fi
  xcrun xcstringstool compile "$catalog" --output-directory "$host/Resources"
  preview="$host/MacOS/DesignPreview"
  xcrun swiftc -D PRODUCTION_PANEL -target arm64-apple-macosx26.0 -swift-version 6 "$scratch/ProductionPanel.swift" \
    "$scratch/SceneProjection.swift" "$scratch/ProductionSceneView.swift" \
    Sources/MixerStatusPanel.swift Sources/Localization.swift Sources/OutputProfile.swift Sources/StartupOptions.swift Sources/UpdateController.swift Sources/ManagedApp.swift Sources/MixerSettingsView.swift -framework Carbon -framework ServiceManagement Sources/VolumePercent.swift Sources/ProcessOutputActivity.swift Sources/SpectrumLayout.swift Sources/MixGlideMark.swift Sources/ThemeColor.swift Sources/MixerAppearance.swift Sources/MixerVolumeWheel.swift Sources/RouteNotice.swift Sources/MixerHoverFeedback.swift Sources/SystemOutputModel.swift "$scratch/ProductionSystemOutputView.swift" Tools/DesignPreview/DesignPreview.swift -o "$preview"
  if [[ "$1" == --readme ]]; then
    # Simulated apps only. Never use local review captures in documentation.
    mkdir -p "$out/readme"
    for lang in en zh-Hans; do
      "$preview" system-fixed-comparison-reference-readme-volume-active-meters-capsule-dark "$out/readme/capsule-$lang.png" -AppleLanguages "($lang)"
      "$preview" system-fixed-comparison-reference-readme-volume-active-classic-light "$out/readme/classic-$lang.png" -AppleLanguages "($lang)"
    done
    exit 0
  fi
  if [[ "$1" == --meters ]]; then
    for layout in classic capsule; do
      for style in dark light; do
        "$preview" "system-fixed-comparison-reference-meters-$layout-$style" "$out/meters-$layout-$style.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
      done
    done
    for effect in gradient outline waveform glow; do
      for scheme in dark light; do
        "$preview" "system-fixed-comparison-reference-meters-capsule-$effect-$scheme" "$out/meters-$effect-$scheme.png" -AppleLanguages '(zh-Hans)'
      done
    done
    "$preview" verify-menus - -AppleLanguages '(zh-Hans)'
    "$preview" verify-menus - -AppleLanguages '(en)'
    "$preview" system-fixed-comparison-reference-favorite-capsule-dark "$out/favorite-capsule.png" -AppleLanguages '(zh-Hans)'
    "$preview" system-fixed-comparison-reference-favorite-classic-light "$out/favorite-classic.png" -AppleLanguages '(en)'
    "$preview" settings-verify-meters - -AppleLanguages '(zh-Hans)'
    "$preview" settings-verify-meters - -AppleLanguages '(en)'
    "$preview" verify-capsule meters
    exit 0
  fi
  if [[ "$1" == --volume ]]; then
    for mode in offer checking another silent active error resume; do
      "$preview" "system-fixed-comparison-reference-volume-$mode-dark" "$out/volume-$mode-zh.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
      "$preview" "system-fixed-comparison-reference-volume-$mode-light" "$out/volume-$mode-en.png" -AppleLanguages '(en)' -AppleLocale en_US
    done
    sizes="$(sips -g pixelWidth -g pixelHeight "$out"/volume-*.png | grep pixel | sort -u)"
    [[ "$(echo "$sizes" | wc -l)" -eq 2 ]] || { echo "$sizes"; exit 1; }
    echo "PASS: constant panel size for seven software volume states in English and Chinese"
    exit 0
  fi
  if [[ "$1" == --first-click ]]; then
    result=0
    for target in row classic badge classic-badge classic-long-badge header header-empty classic-header-empty mute mute-edge classic-mute-edge output status-order status-classic-slider status-header status-header-wait status-classic-header status-classic-header-wait status-navigation-wait; do
      "$preview" verify-first-click "$target" || result=1
    done
    exit "$result"
  fi
  if [[ "$1" == --experience ]]; then
    "$preview" settings-light "$out/settings-zh.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
    "$preview" settings-dark "$out/settings-en.png" -AppleLanguages '(en)' -AppleLocale en_US
    for variant in "" "-hover" "-devicehover" "-pinhover"; do
      "$preview" "system-fixed-comparison-reference-classic${variant}-light" "$out/reference-classic${variant}.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
      "$preview" "system-fixed-comparison-reference${variant}-dark" "$out/reference-capsule${variant}.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
    done
    "$preview" verify-hover-pairs "$out"
    "$preview" verify-menus - -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
    "$preview" verify-menus - -AppleLanguages '(en)' -AppleLocale en_US
    "$preview" system-fixed-comparison-reference-classic-longdevice-devicehover-dark "$out/classic-device-hover-zh.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
    "$preview" system-fixed-comparison-reference-meters-classic-longdevice-devicehover-light "$out/classic-long-en.png" -AppleLanguages '(en)' -AppleLocale en_US
    "$preview" system-fixed-comparison-reference-meters-longdevice-devicehover-dark "$out/capsule-long-zh.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
    "$preview" system-fixed-comparison-classic-light "$out/classic-zh.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
    "$preview" system-fixed-comparison-classic-dark "$out/classic-en.png" -AppleLanguages '(en)' -AppleLocale en_US
    "$preview" system-ready-minimal-light "$out/minimal-zh.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
    "$preview" system-fixed-comparison-dark "$out/routing-zh.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
    "$preview" system-fixed-comparison-light "$out/routing-en.png" -AppleLanguages '(en)' -AppleLocale en_US
    "$preview" system-welcome-light "$out/welcome-zh.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
    "$preview" system-ready-light "$out/ready-zh.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
    "$preview" system-welcome-dark "$out/welcome-en.png" -AppleLanguages '(en)' -AppleLocale en_US
    "$preview" system-ready-dark "$out/ready-en.png" -AppleLanguages '(en)' -AppleLocale en_US
    exit 0
  fi
  if [[ "$1" == --settings ]]; then
    "$preview" settings-privacy "$out/settings-privacy-zh.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
    "$preview" settings-privacy-dark "$out/settings-privacy-en.png" -AppleLanguages '(en)' -AppleLocale en_US
    "$preview" settings-general "$out/settings-general-zh.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
    "$preview" settings-general-dark "$out/settings-general-en.png" -AppleLanguages '(en)' -AppleLocale en_US
    "$preview" settings-ignored-dark "$out/settings-apps-en.png" -AppleLanguages '(en)' -AppleLocale en_US
    "$preview" settings-ignored-empty-dark "$out/settings-empty-en.png" -AppleLanguages '(en)' -AppleLocale en_US
    "$preview" settings-light "$out/settings-zh.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
    "$preview" settings-dark "$out/settings-en.png" -AppleLanguages '(en)' -AppleLocale en_US
    "$preview" settings-waveform-dark "$out/settings-waveform-zh.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
    "$preview" settings-waveform-light "$out/settings-waveform-en.png" -AppleLanguages '(en)' -AppleLocale en_US
    "$preview" settings-ignored "$out/settings-ignored.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
    printf '%s\n' "$out/settings-zh.png" "$out/settings-en.png" "$out/settings-ignored.png"
    exit 0
  fi
  if [[ "$1" == --issue-review ]]; then
    "$preview" verify-issue-layout - -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
    "$preview" verify-issue-layout - -AppleLanguages '(en)' -AppleLocale en_US
    "$preview" verify-native-hover -
    "$preview" verify-capsule -
    "$preview" issue-panel-light "$scratch/issue-panel-light.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
    "$preview" issue-detail-light "$scratch/issue-detail-light.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
    "$preview" issue-panel-dark "$scratch/issue-panel-dark.png" -AppleLanguages '(en)' -AppleLocale en_US
    "$preview" issue-detail-dark "$scratch/issue-detail-dark.png" -AppleLanguages '(en)' -AppleLocale en_US
    board="$out/MixGlide-$version-行内异常详情离屏预览.png"
    "$preview" compose-issue "$board" "$scratch/issue-panel-light.png" "$scratch/issue-detail-light.png" "$scratch/issue-panel-dark.png" "$scratch/issue-detail-dark.png"
    printf '%s\n' "$board"
    exit 0
  fi
  if [[ "$1" == --system-output-capture ]]; then
    capture="$2"
    mkdir -p "$capture"
    menu_suffix=''
    if [[ -n "${4:-}" ]]; then menu_suffix='-menu'; fi
    "$preview" "system-available$menu_suffix-light" "$capture/available.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
    "$preview" "system-fixed$menu_suffix-dark" "$capture/fixed.png" -AppleLanguages '(en)' -AppleLocale en_US
    if [[ -n "${4:-}" ]]; then
      board="$out/MixGlide-$version-系统输出离屏对照.png"
      "$preview" compose-system-output "$board" "$4" "$capture"
      printf '%s\n' "$board"
    fi
    exit 0
  fi
  if [[ "$1" == --review-capture ]]; then
    capture="$2"
    mkdir -p "$capture"
    for state in normal activity scene-create scene-plan; do
      for theme in light dark; do
        "$preview" "review-$state-$theme" "$capture/$state-en-$theme.png" -AppleLanguages '(en)' -AppleLocale en_US
        "$preview" "review-$state-$theme" "$capture/$state-zh-$theme.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
      done
    done
    if [[ -n "${4:-}" ]]; then
      board="$out/MixGlide-$version-界面复盘前后对照.png"
      "$preview" compose-review "$board" "$4" "$capture"
      printf '%s\n' "$board"
    fi
    exit 0
  fi
  if [[ "$1" == --scenes ]]; then
    "$preview" review-scene-create-light "$out/scene-create-zh.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
    "$preview" review-scene-create-expanded-dark "$out/scene-expanded-en.png" -AppleLanguages '(en)' -AppleLocale en_US
    "$preview" scene-light "$scratch/light.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
    "$preview" scene-dark "$scratch/dark.png" -AppleLanguages '(en)' -AppleLocale en_US
    board="$out/MixGlide-$version-音量场景离屏预览.png"
    "$preview" compose-scenes "$board" "$scratch/light.png" "$scratch/dark.png"
    printf '%s\n' "$board"
    exit 0
  fi
  if [[ "$1" == --activity ]]; then
    "$preview" activity-light "$scratch/light.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
    "$preview" activity-dark "$scratch/dark.png" -AppleLanguages '(en)' -AppleLocale en_US
    board="$out/MixGlide-$version-音频流活动离屏预览.png"
    "$preview" compose-activity "$board" "$scratch/light.png" "$scratch/dark.png"
    printf '%s\n' "$board"
    exit 0
  fi
  "$preview" production-light "$scratch/light.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
  "$preview" production-dark "$scratch/dark.png" -AppleLanguages '(en)' -AppleLocale en_US
  board="$out/MixGlide-$version-生产面板离屏预览.png"
  "$preview" compose "$board" "$scratch/light.png" "$scratch/dark.png"
  printf '%s\n' "$board"
  exit 0
fi
if (( $# != 0 )); then
  printf 'Usage: %s [--readme|--production|--scenes|--activity|--ui-review <baseline-commit>|--system-output-review <baseline-commit>|--issue-review]\n' "$0" >&2
  exit 2
fi

git show 09b588c:Sources/AppMixer.swift > "$scratch/BaselineAppMixer.swift"
git show 09b588c:Resources/Localizable.xcstrings > "$scratch/BaselineLocalizable.xcstrings"
python3 - "$scratch" <<'PY'
import json
from pathlib import Path
import sys

scratch = Path(sys.argv[1])
source = (scratch / "BaselineAppMixer.swift").read_text()
original, marker, _ = source.partition("@MainActor final class AppDelegate")
assert marker, "Cannot locate the production panel boundary"

# Reproduce the 09b588c offscreen variant with the pin at the end of the name.
start = original.index('            Text("AppMixer")')
boundary = original.index("            if let error", start)
title, menu = original[start:boundary].split("                .contextMenu {\n", 1)
commands, remainder = menu.rsplit("                }\n", 1)
assert not remainder
header = (
    "            PreviewHeader {\n"
    + "\n".join("    " + line for line in title.rstrip().splitlines())
    + "\n            } actions: {\n"
    + "\n".join(line[4:] for line in commands.rstrip().splitlines())
    + "\n            }\n"
)
variant = original[:start] + header + original[boundary:]
variant = variant.replace("struct MixerPanel:", "struct ProposedMixerPanel:")
variant = variant.replace("struct AppRow:", "struct ProposedAppRow:")
variant = variant.replace("AppRow(model: model, app: app, keyboardSelected:", "ProposedAppRow(model: model, app: app, compact: proposedWidth < 560, keyboardSelected:")
variant = variant.replace("@State private var dragRows", "var proposedWidth: CGFloat = 680\n    @State private var dragRows", 1)
variant = variant.replace(".frame(width: 680)", ".frame(width: proposedWidth)", 1)
variant = variant.replace("    var keyboardSelected = false", "    let compact: Bool\n    var keyboardSelected = false", 1)
variant = variant.replace("            HStack(spacing: 8) {", "            HStack(spacing: compact ? 7 : 8) {", 1)

lo = variant.index("                Text(app.name)")
hi = variant.index("                Slider(", lo)
variant = variant[:lo] + """                HStack(spacing: 3) {
                    Text(app.name)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    if model.isPinned(app) {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: compact ? 84 : 104, alignment: .leading)
                .help(app.name)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(app.active ? L10n.text("%@, output active", app.name) : L10n.text("%@, idle", app.name))
                .accessibilityValue(model.isPinned(app) ? L10n.text("Pinned") : "")

""" + variant[hi:]

variant = variant.replace(".frame(maxWidth: 96, alignment:", ".frame(maxWidth: compact ? 71 : 96, alignment:")
variant = variant.replace(".frame(width: 118, alignment:", ".frame(width: compact ? 92 : 118, alignment:")
variant = variant.replace("""                if missing { Image(systemName: "exclamationmark.circle").accessibilityHidden(true) }
                Text(output).lineLimit(1).truncationMode(.tail)""", """                if missing {
                    Text(L10n.text("Offline")).fixedSize()
                        .foregroundStyle(.secondary)
                } else {
                    Text(output).lineLimit(1).truncationMode(.tail)
                }""", 1)
variant = variant.replace("""        guard preference.customized, !model.activeRouteIDs.contains(app.id) else { return nil }
        return model.statuses[app.id] ?? L10n.text("Checking…")""", """        guard preference.customized, !model.activeRouteIDs.contains(app.id) else { return nil }
        let state = model.statuses[app.id] ?? L10n.text("Checking…")
        // Fixture-only projection; a production row would use its typed route state.
        if state == L10n.text("Device unavailable · source mute requested")
            || state == L10n.text("Saved · waiting for the app to start") { return nil }
        return state""", 1)
variant = variant.replace(""".frame(height: min(420, CGFloat(rows.count * 44 + rows.filter {
                    !$0.controllable || (model.preference($0).customized && !model.activeRouteIDs.contains($0.id))
                }.count * 52)))""", ".frame(height: min(420, CGFloat(rows.count * 45)))", 1)
(scratch / "PriorPanel.swift").write_text(variant)

# Derive the approved row-leading button without touching the baseline or product source.
candidate = variant.replace("ProposedMixerPanel", "LeadingPinMixerPanel").replace("ProposedAppRow", "LeadingPinAppRow")
candidate = candidate.replace("            HStack(spacing: compact ? 7 : 8) {", "            HStack(spacing: compact ? 5 : 7) {", 1)
candidate = candidate.replace("""                Group {
                    if let url = app.url""", """                PreviewPinButton(model: model, app: app)
                Group {
                    if let url = app.url""", 1)
lo = candidate.index("                HStack(spacing: 3) {")
hi = candidate.index("                Slider(", lo)
candidate = candidate[:lo] + """                Text(app.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .frame(width: compact ? 68 : 104, alignment: .leading)
                    .help(app.name)
                    .accessibilityLabel(app.active ? L10n.text("%@, output active", app.name) : L10n.text("%@, idle", app.name))

""" + candidate[hi:]
candidate = candidate.replace(".frame(width: 48, alignment: .trailing)", ".frame(width: compact ? 42 : 48, alignment: .trailing)", 1)
candidate = candidate.replace(".frame(width: 20, height: 25)", """.font(.system(size: 11))
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())""", 1)
candidate = candidate.replace("""            HStack(spacing: 4) {
                if missing {
                    Text(L10n.text("Offline")).fixedSize()
                        .foregroundStyle(.secondary)
                } else {
                    Text(output).lineLimit(1).truncationMode(.tail)
                }
            }
            .font(.system(size: 12))
            .frame(maxWidth: compact ? 71 : 96, alignment: .leading)""", """            Text(previewOutputName(missing ? L10n.text("Offline") : output, width: compact ? 57 : 79))
                .lineLimit(1)
                .truncationMode(.tail)
                .font(.system(size: 11))
                .foregroundStyle(missing ? Color.secondary : Color.primary)
                .padding(.trailing, 17)
                .frame(width: compact ? 86 : 108, height: 26, alignment: .leading)
                .contentShape(Rectangle())""", 1)
candidate = candidate.replace(""".menuStyle(.borderlessButton)
        .frame(width: compact ? 92 : 118, alignment: .leading)""", """.menuStyle(.borderlessButton)
        .controlSize(.small)
        .menuIndicator(.hidden)
        .frame(width: compact ? 86 : 108, height: 26, alignment: .leading)
        .overlay(alignment: .trailing) {
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .semibold))
                .padding(.trailing, 5)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }""", 1)
candidate = candidate.replace("CGFloat(rows.count * 45)", "CGFloat(rows.count * 47)", 1)
(scratch / "LeadingPinPanel.swift").write_text(candidate)

catalog = json.loads((scratch / "BaselineLocalizable.xcstrings").read_text())
for key, english, chinese in [
    ("AppMixer Actions", "AppMixer Actions", "AppMixer 操作"),
    ("Pinned", "Pinned", "已固定"),
    ("Not pinned", "Not pinned", "未固定"),
    ("Pin %@", "Pin %@", "固定 %@"),
    ("Unpin %@", "Unpin %@", "取消固定 %@"),
    ("Offline", "Offline", "未连接"),
    ("Preview Music", "Music", "音乐"),
    ("Preview Built-in Speakers", "Mac mini Speakers", "Mac mini 扬声器"),
    ("Preview Long Application Name", "Archive Workspace with a Very Long Name", "媒体归档工作台与很长的应用名"),
]:
    catalog["strings"][key] = {"extractionState": "manual", "localizations": {
        lang: {"stringUnit": {"state": "translated", "value": value}}
        for lang, value in [("en", english), ("zh-Hans", chinese)]
    }}
(scratch / "Localizable.xcstrings").write_text(json.dumps(catalog, ensure_ascii=False))
PY


xcrun xcstringstool compile "$scratch/Localizable.xcstrings" --output-directory "$host/Resources"
xcrun swiftc -target arm64-apple-macosx26.0 -swift-version 6 "$scratch/PriorPanel.swift" "$scratch/LeadingPinPanel.swift" \
  Sources/Localization.swift Sources/OutputProfile.swift Tools/DesignPreview/DesignPreview.swift -o "$host/MacOS/DesignPreview"

preview="$host/MacOS/DesignPreview"
"$preview" prior-light "$scratch/prior-light.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
"$preview" leading-light "$scratch/leading-light.png" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
"$preview" prior-dark "$scratch/prior-dark.png" -AppleLanguages '(en)' -AppleLocale en_US
"$preview" leading-dark "$scratch/leading-dark.png" -AppleLanguages '(en)' -AppleLocale en_US
comparison="$out/MixGlide-Compact-行首图钉设计对照.png"
"$preview" compose "$comparison" "$scratch/prior-light.png" "$scratch/leading-light.png" "$scratch/prior-dark.png" "$scratch/leading-dark.png"
printf '%s\n' "$comparison"
