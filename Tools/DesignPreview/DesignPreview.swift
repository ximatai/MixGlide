import AppKit
import SwiftUI

struct AudioApp: Identifiable {
    let id: String
    let name: String
    var url: URL? = nil
    var active = true
    var sourceDevices: Set<UInt32> = []
    var controllable = true
}

struct OutputDevice: Identifiable {
    let id: UInt32
    let uid: String
    let name: String
    var hasPhysicalInput = false
}

struct Preference {
    var volume = 100.0
    var muted = false
    var outputUID: String?
    var outputName: String?
    var customized: Bool { volume != 100 || muted || outputUID != nil }
}

// This target has no audio controller, UserDefaults, clipboard, or app picker.
@MainActor final class MixerModel: ObservableObject {
    let apps: [AudioApp]
    let devices: [OutputDevice]
    let activeRouteIDs: Set<String> = ["safari", "quicktime"]
    let globalError: String? = nil
    let defaultID: UInt32 = 1
    let enabled = false
    @Published var needsConsent = false
    @Published private var pinnedAppIDs: Set<String> = ["archive"]

    init() {
        apps = [
            AudioApp(id: "safari", name: "Safari", url: URL(fileURLWithPath: "/Applications/Safari.app")),
            AudioApp(id: "music", name: L10n.text("Preview Music"), url: URL(fileURLWithPath: "/System/Applications/Music.app")),
            AudioApp(id: "quicktime", name: "QuickTime Player", url: URL(fileURLWithPath: "/System/Applications/QuickTime Player.app")),
            AudioApp(id: "archive", name: L10n.text("Preview Long Application Name"), active: false)
        ]
        devices = [OutputDevice(id: 1, uid: "speaker", name: L10n.text("Preview Built-in Speakers"))]
    }

    var statuses: [String: String] {
        [
            "safari": L10n.text("Rendering to %@ · device playback is not verified", devices[0].name),
            "music": L10n.text("Device unavailable · source mute requested"),
            "quicktime": L10n.text("Original app playback path"),
            "archive": L10n.text("Saved · waiting for the app to start")
        ]
    }

    func preference(_ app: AudioApp) -> Preference {
        switch app.id {
        case "safari": Preference(volume: 62)
        case "music": Preference(volume: 35, muted: true, outputUID: "offline", outputName: "Studio USB Headphones · Stream Monitor 2")
        case "archive": Preference(volume: 48)
        default: Preference()
        }
    }

    func isPinned(_ app: AudioApp) -> Bool { pinnedAppIDs.contains(app.id) }
    func edit(_ app: AudioApp, _ change: (inout Preference) -> Void) {}
    func reset(_ app: AudioApp) {}
    func resetVolume(_ app: AudioApp) {}
    func togglePinned(_ app: AudioApp) {
        if pinnedAppIDs.remove(app.id) == nil {
            pinnedAppIDs.insert(app.id)
        }
    }
    func toggleEnabled() {}
    func deferConsent() {}
    func chooseApplicationToPin() {}
    func retry() {}
    func copyDiagnostics() {}
}

struct PreviewHeader<Title: View, Actions: View>: View {
    @ViewBuilder let title: () -> Title
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack {
            title()
            Spacer(minLength: 12)
            Menu(content: actions) {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(minWidth: 24, minHeight: 22)
            }
            .buttonStyle(.borderless)
            .menuStyle(.borderlessButton)
            .accessibilityLabel(L10n.text("AppMixer Actions"))
            .help(L10n.text("AppMixer Actions"))
            .padding(.trailing, 12)
        }
        .frame(minHeight: 32)
    }
}

@MainActor struct PreviewPinButton: View {
    @ObservedObject var model: MixerModel
    let app: AudioApp

    var body: some View {
        let pinned = model.isPinned(app)
        let action = pinned ? L10n.text("Unpin %@", app.name) : L10n.text("Pin %@", app.name)
        return Button {
            model.togglePinned(app)
        } label: {
            Image(systemName: pinned ? "pin.fill" : "pin")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(pinned ? Color.accentColor : .secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!app.controllable)
        .help(action)
        .accessibilityLabel(action)
        .accessibilityValue(pinned ? L10n.text("Pinned") : L10n.text("Not pinned"))
    }
}

// The native borderless menu can size its visible title independently of its
// SwiftUI label frame. Truncate only the rendered title to protect the arrow.
func previewOutputName(_ name: String, width: CGFloat) -> String {
    let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11)]
    guard (name as NSString).size(withAttributes: attributes).width > width else { return name }
    var prefix = name[...]
    while !prefix.isEmpty {
        prefix = prefix.dropLast()
        let visibleTitle = prefix.trimmingCharacters(in: .whitespaces) + "…"
        if (visibleTitle as NSString).size(withAttributes: attributes).width <= width {
            return visibleTitle
        }
    }
    return "…"
}

@main @MainActor struct DesignPreview {
    static func main() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let args = CommandLine.arguments
        if args[1] == "compose" {
            let images = args[3...6].map { NSImage(contentsOfFile: $0)! }
            try render(board(images), to: args[2], appearance: .aqua)
            return
        }

        let model = MixerModel()
        let dark = args[1].hasSuffix("-dark")
        let width: CGFloat = dark ? 520 : 680
        let panel = args[1].hasPrefix("prior-") ? AnyView(ProposedMixerPanel(model: model, proposedWidth: width))
            : AnyView(LeadingPinMixerPanel(model: model, proposedWidth: width))
        try render(
            panel
                .frame(width: width)
                .background(Color(nsColor: .windowBackgroundColor))
                .preferredColorScheme(dark ? .dark : .light),
            to: args[2],
            appearance: dark ? .darkAqua : .aqua
        )
    }

    private static func board(_ images: [NSImage]) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 7) {
                Text("AppMixer · Compact")
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(Color(red: 0.12, green: 0.15, blue: 0.20))
                Text("行首图钉 · 原生 SwiftUI 离屏对照 · 模拟数据，非实际应用截图")
                    .font(.system(size: 13))
                    .foregroundStyle(Color(red: 0.30, green: 0.35, blue: 0.42))
            }
            card("上一轮 · 名称列图钉状态", detail: "简体中文 · 浅色 · 680 pt", image: images[0], headline: false)
            card("已确认 · 行首图钉按钮", detail: "简体中文 · 浅色 · 680 pt", image: images[1], headline: true)
            card("上一轮 · 名称列图钉状态", detail: "English · 深色 · 520 pt", image: images[2], headline: false)
            card("已确认 · 行首图钉按钮", detail: "English · 深色 · 520 pt", image: images[3], headline: true)
        }
        .padding(28)
        .frame(width: 752, alignment: .leading)
        .background(Color(red: 0.93, green: 0.95, blue: 0.97))
    }

    private static func card(_ title: String, detail: String, image: NSImage, headline: Bool) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(headline ? Color(red: 0.13, green: 0.31, blue: 0.53) : Color(red: 0.12, green: 0.15, blue: 0.20))
                Spacer()
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(red: 0.35, green: 0.40, blue: 0.46))
            }
            Image(nsImage: image)
                .resizable()
                .frame(width: image.size.width, height: image.size.height)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.black.opacity(0.08)))
        }
    }

    private static func render(_ content: some View, to path: String, appearance: NSAppearance.Name) throws {
        NSApp.appearance = NSAppearance(named: appearance)
        let hosting = NSHostingView(rootView: content)
        hosting.appearance = NSAppearance(named: appearance)
        let fitted = hosting.fittingSize
        let size = CGSize(width: ceil(fitted.width), height: ceil(fitted.height))
        hosting.frame = CGRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        bitmap.size = size
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
