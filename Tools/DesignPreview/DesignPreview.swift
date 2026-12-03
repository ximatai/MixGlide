import AppKit
import SwiftUI

struct AudioApp: Identifiable {
    let id: String
    let name: String
    var url: URL? = nil
    var active = true
    var processes: [UInt32] { active ? [1] : [] }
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
    #if PRODUCTION_PANEL
    let activeRouteIDs: Set<String> = ["safari"]
    #else
    let activeRouteIDs: Set<String> = ["safari", "quicktime"]
    #endif
    let globalError: String? = nil
    let defaultID: UInt32 = 1
    let enabled = false
    @Published var needsConsent = false
    #if PRODUCTION_PANEL
    @Published private var pinnedAppIDs: Set<String> = ["quicktime", "archive"]
    #else
    @Published private var pinnedAppIDs: Set<String> = ["archive"]
    #endif

    init(previewOutputName: String? = nil) {
        #if PRODUCTION_PANEL
        let chinese = Bundle.main.preferredLocalizations.first == "zh-Hans"
        let music = chinese ? "音乐" : "Music"
        let archive = chinese ? "媒体归档工作台与很长的应用名" : "Archive Workspace with a Very Long Name"
        let speakers = chinese ? "Mac mini 扬声器" : "Mac mini Speakers"
        #else
        let music = L10n.text("Preview Music")
        let archive = L10n.text("Preview Long Application Name")
        let speakers = L10n.text("Preview Built-in Speakers")
        #endif
        apps = [
            AudioApp(id: "safari", name: "Safari", url: URL(fileURLWithPath: "/Applications/Safari.app")),
            AudioApp(id: "music", name: music, url: URL(fileURLWithPath: "/System/Applications/Music.app")),
            AudioApp(id: "quicktime", name: "QuickTime Player", url: URL(fileURLWithPath: "/System/Applications/QuickTime Player.app")),
            AudioApp(id: "archive", name: archive, active: false)
        ]
        devices = [OutputDevice(id: 1, uid: "speaker", name: previewOutputName ?? speakers)]
    }

    #if PRODUCTION_PANEL
    var processOutputActivity: ProcessOutputActivity?
    var showRouteIssues = true
    var testRowIssue: RouteNotice?
    let outputInventoryKnown = true

    var statuses: [String: RouteNotice] {
        if let testRowIssue { return ["music": testRowIssue] }
        guard showRouteIssues else { return [:] }
        return [
            "safari": .init(L10n.text("Rendering to %@ · device playback is not verified", devices[0].name)),
            "music": .init(L10n.text("Processing and source mute failed: %@ Original playback may continue.",
                                    L10n.text("Audio could not start")), display: .safetyDetail),
            "quicktime": .init(L10n.text("No rendered frames for 4 seconds after one recovery attempt"),
                                display: .failure(revision: 1, selectedOutputUID: "speaker", evidence: .confirmedRoute)),
            "archive": .init(L10n.text("Saved · waiting for the app to start"), display: .waitingForApp)
        ]
    }
    let permissionNotice: MixerPermissionNotice? = nil

    func routeNotice(for app: AudioApp) -> RouteNotice? {
        currentRouteNotice(statuses[app.id], revision: 1, appliedRevision: 1)
    }

    func isSelectedOutputUnavailable(for app: AudioApp) -> Bool {
        let uid = preference(app).outputUID
        return confirmedOutputUnavailable(uid: uid, inventoryKnown: outputInventoryKnown,
                                          containsUID: devices.contains { $0.uid == uid })
    }

    func rowIssue(for app: AudioApp) -> MixerRowIssue? {
        classifyMixerRowIssue(outputUnavailable: isSelectedOutputUnavailable(for: app),
                              currentNotice: routeNotice(for: app),
                              rendering: activeRouteIDs.contains(app.id), globallyBlocked: false)
    }
    #else
    var statuses: [String: String] {
        [
            "safari": L10n.text("Rendering to %@ · device playback is not verified", devices[0].name),
            "music": L10n.text("Device unavailable · source mute requested"),
            "quicktime": L10n.text("Original app playback path"),
            "archive": L10n.text("Saved · waiting for the app to start")
        ]
    }

    #endif

    func preference(_ app: AudioApp) -> Preference {
        switch app.id {
        case "safari": return Preference(volume: 62)
        case "music":
            #if PRODUCTION_PANEL
            if showRouteIssues {
                return Preference(volume: 35, muted: true, outputUID: "offline", outputName: "Studio USB Headphones · Stream Monitor 2")
            }
            #endif
            return Preference(volume: 35, muted: true)
        case "archive": return Preference(volume: 48)
        #if PRODUCTION_PANEL
        case "quicktime": return Preference(outputUID: "speaker")
        #endif
        default: return Preference()
        }
    }

    func isPinned(_ app: AudioApp) -> Bool { pinnedAppIDs.contains(app.id) }
    func edit(_ app: AudioApp, _ change: (inout Preference) -> Void) {}
    func reset(_ app: AudioApp) {}
    func resetVolume(_ app: AudioApp) {}
    #if PRODUCTION_PANEL
    let canUndoAudioChange = false
    let isSceneUndoPending = false
    let sceneChangePending = false
    let canRetryCurrentRowIssue = false

    var sceneCandidates: [VolumeSceneApp] {
        apps.map { app in
            let p = preference(app)
            return VolumeSceneApp(id: app.id, name: app.name, volume: p.volume, muted: p.muted)
        }
    }

    var fixtureSceneName: String {
        Bundle.main.preferredLocalizations.first == "zh-Hans" ? "专注阅读" : "Focus Reading"
    }

    var volumeScenes: [VolumeScene] {
        let name = Bundle.main.preferredLocalizations.first == "zh-Hans" ? "安静阅读" : "Quiet Reading"
        let desired: [String: Double] = ["safari": 25, "music": 40, "archive": 20]
        let selected = sceneCandidates.compactMap { app -> VolumeSceneApp? in
            guard let volume = desired[app.id] else { return nil }
            return VolumeSceneApp(id: app.id, name: app.name, volume: volume, muted: app.muted)
        }
        return [VolumeScene(id: UUID(uuidString: "CFEB6014-A1D1-4925-B62F-B242F92B5CDD")!, name: name, apps: selected)]
    }

    func previewVolumeScene(_ id: UUID) -> VolumeScenePreview? {
        guard let scene = volumeScenes.first(where: { $0.id == id }) else { return nil }
        let values = apps.map { app in
            let route = activeRouteIDs.contains(app.id)
                ? VolumeSceneRoute(processes: app.processes, selectedOutputUID: nil, outputID: 1, outputUID: "speaker")
                : nil
            return (app.id, VolumeSceneSource(app: app, preference: preference(app), route: route))
        }
        return makeVolumeScenePreview(scene, sources: Dictionary(uniqueKeysWithValues: values))
    }

    func saveVolumeScene(name: String, appIDs: Set<String>) -> Bool { false }
    func deleteVolumeScene(_ id: UUID) {}
    func applyVolumeScene(_ preview: VolumeScenePreview) async -> VolumeSceneApplyResult { .unavailable }

    var orderedPinnedApps: [AudioApp] { apps.filter { pinnedAppIDs.contains($0.id) } }

    func canMovePinnedApp(_ id: AudioApp.ID, by offset: Int) -> Bool {
        let pins = orderedPinnedApps
        guard let index = pins.firstIndex(where: { $0.id == id }) else { return false }
        return pins.indices.contains(index + offset)
    }

    func movePinnedApp(_ id: AudioApp.ID, by offset: Int) {}

    func beginVolumeGesture(for app: AudioApp) -> UUID? { nil }
    func endVolumeGesture(_ gesture: UUID) {}
    func setVolume(for app: AudioApp, to value: Double, gesture: UUID? = nil) {}
    func toggleMute(for app: AudioApp) {}
    func undoAudioChange(onSceneRejected: @escaping @MainActor () -> Void = {}) {}
    #endif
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

#if PRODUCTION_PANEL
@MainActor private final class PreviewSystemOutputBackend: SystemOutputBackend {
    let topologyEpoch: UInt64 = 0
    let reading: SystemOutputReading?
    let options: [SystemOutputOption]

    init(reading: SystemOutputReading?, options: [SystemOutputOption] = []) {
        self.reading = reading
        self.options = options
    }
    func startObserving(_ changed: @escaping @MainActor @Sendable () -> Void) -> Bool { true }
    func stopObserving() {}
    func read() -> SystemOutputReading? { reading }
    func outputInventory() -> SystemOutputInventory? {
        SystemOutputInventory(options: options, canSetDefault: true)
    }
    func switchOutput(uid: String, from device: SystemOutputDevice, epoch: UInt64) -> Bool { false }
    func monitor(_ reading: SystemOutputReading?) -> SystemOutputMonitoring {
        SystemOutputMonitoring(volume: reading?.volume != nil, mute: reading?.muted != nil)
    }
    func write(_ change: SystemOutputChange, to device: SystemOutputDevice, epoch: UInt64) -> Bool { false }
}

@MainActor extension SystemOutputModel {
    convenience init() { self.init(backend: PreviewSystemOutputBackend(reading: nil)) }
}
#endif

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
        #if PRODUCTION_PANEL
        if args[1] == "verify-native-hover" {
            try SystemOutputView.verifyPreviewHover()
            return
        }
        if args[1] == "verify-issue-layout" {
            let failures: [RouteNotice?] = [nil, previewHeldWarning, nil, previewHeldWarning, nil]
            let heights = failures.enumerated().map { step, warning in
                NSHostingView(rootView: issueFixture(warning: warning, volume: Double(step + 1) / 10)).fittingSize.height
            }
            guard let first = heights.first, first > 0, heights.allSatisfy({ $0 == first }) else {
                throw NSError(domain: "AppMixer preview layout", code: 1, userInfo: ["heights": heights])
            }
            print("PASS: fixed-height panel across five synthetic output-volume and issue states at \(first) pt")
            return
        }
        if args[1].hasPrefix("issue-panel-") {
            let dark = args[1].hasSuffix("-dark")
            try render(issueFixture(warning: previewHeldWarning, volume: 0.42)
                .background(Color(nsColor: .windowBackgroundColor))
                .preferredColorScheme(dark ? .dark : .light), to: args[2], appearance: dark ? .darkAqua : .aqua)
            return
        }
        if args[1].hasPrefix("issue-detail-") {
            let dark = args[1].hasSuffix("-dark")
            try render(MixerPanel.previewIssuePopover(detail: previewHeldWarning.message)
                .background(Color(nsColor: .windowBackgroundColor))
                .preferredColorScheme(dark ? .dark : .light), to: args[2], appearance: dark ? .darkAqua : .aqua)
            return
        }
        #endif
        if args[1] == "compose-issue" {
            let images = args.dropFirst(3).map { NSImage(contentsOfFile: $0)! }
            try render(issueBoard(images), to: args[2], appearance: .aqua)
            return
        }
        if args[1] == "compose-system-output" {
            try render(systemOutputBoard(before: args[3], after: args[4]), to: args[2], appearance: .aqua)
            return
        }
        if args[1] == "compose-review" {
            try render(reviewBoard(before: args[3], after: args[4]), to: args[2], appearance: .aqua)
            return
        }
        if args[1].hasPrefix("compose") {
            let images = args.dropFirst(3).map { NSImage(contentsOfFile: $0)! }
            try render(board(images, mode: args[1]), to: args[2], appearance: .aqua)
            return
        }

        let dark = args[1].hasSuffix("-dark")
        let fixedSystemOutput = args[1].hasPrefix("system-fixed")
        let model = MixerModel(previewOutputName: fixedSystemOutput ? "External Display Audio — Recording Workstation" : nil)
        #if PRODUCTION_PANEL
        if args[1].hasPrefix("review-scene-create") {
            let content = VolumeScenesView(previewModel: model, name: model.fixtureSceneName, appIDs: ["safari", "music"])
                .background(Color(nsColor: .windowBackgroundColor))
                .preferredColorScheme(dark ? .dark : .light)
            try render(content, to: args[2], appearance: dark ? .darkAqua : .aqua)
            return
        }
        if args[1].hasPrefix("scene-") || args[1].hasPrefix("review-scene-plan") {
            let scene = model.volumeScenes[0]
            let plan = model.previewVolumeScene(scene.id)!
            let content = VolumeScenesView(previewModel: model, scene: scene, plan: plan)
                .background(Color(nsColor: .windowBackgroundColor))
                .preferredColorScheme(dark ? .dark : .light)
            try render(content, to: args[2], appearance: dark ? .darkAqua : .aqua)
            return
        }
        #endif
        let systemOutputCase = args[1].hasPrefix("system-")
        let reviewing = args[1].hasPrefix("review-") || systemOutputCase
        let width: CGFloat = dark || reviewing ? 520 : 680
        #if PRODUCTION_PANEL
        let showingActivity = args[1].hasPrefix("activity-") || args[1].hasPrefix("review-activity")
        if reviewing { model.showRouteIssues = showingActivity }
        if showingActivity {
            model.processOutputActivity = ProcessOutputActivity(apps: model.apps, observedAt: .now)
        }
        let search: String? = if args[1].hasPrefix("review-query") {
            "Safari"
        } else if args[1].hasPrefix("review-empty") {
            "no-match"
        } else if args[1].hasPrefix("search-") {
            dark ? "no-match" : "Safari"
        } else { nil }
        let draft = dark && !reviewing && search == nil && !showingActivity ? MixerVolumeDraft(appID: "safari", openingFocus: nil, text: "37") : nil
        let builtIn = SystemOutputOption(uid: "preview-speaker", name: dark ? "Mac mini Speakers" : "Mac mini 扬声器")
        let display = SystemOutputOption(uid: "preview-display", name: dark ? "External Display Audio — Recording Workstation" : "外接显示器音频")
        let selected = fixedSystemOutput ? display : builtIn
        let systemReading: SystemOutputReading? = if systemOutputCase {
            SystemOutputReading(device: SystemOutputDevice(objectID: 1, uid: selected.uid),
                                name: selected.name, volume: fixedSystemOutput ? nil : 0.42,
                                muted: fixedSystemOutput ? nil : false)
        } else { nil }
        let showMenu = args[1].contains("-menu-")
        let outputModel = SystemOutputModel(backend: PreviewSystemOutputBackend(
            reading: systemReading, options: systemOutputCase ? [builtIn, display] : []
        ))
        outputModel.start()
        let panel = MixerPanel(previewModel: model, width: width, draft: draft, search: search,
                               previewSystemOutput: outputModel)
            .overlay(alignment: .topLeading) {
                if showMenu {
                    previewOutputMenu(outputModel.state)
                        .padding(.leading, dark ? 93 : 70)
                        .padding(.top, 74)
                }
            }
        #else
        let panel = args[1].hasPrefix("prior-") ? AnyView(ProposedMixerPanel(model: model, proposedWidth: width))
            : AnyView(LeadingPinMixerPanel(model: model, proposedWidth: width))
        #endif
        try render(
            panel
                .frame(width: width)
                .background(Color(nsColor: .windowBackgroundColor))
                .preferredColorScheme(dark ? .dark : .light),
            to: args[2],
            appearance: dark ? .darkAqua : .aqua
        )
    }

    #if PRODUCTION_PANEL
    private static func previewOutputMenu(_ state: SystemOutputControlState) -> some View {
        // Native menus are drawn in a separate window. This fixture mirrors the
        // same options and system-confirmed selection without opening that window.
        VStack(alignment: .leading, spacing: 0) {
            ForEach(state.outputDevices) { option in
                HStack(spacing: 7) {
                    Image(systemName: "checkmark")
                        .frame(width: 13)
                        .opacity(option.uid == state.defaultUID ? 1 : 0)
                    Text(option.name).lineLimit(1)
                    Spacer(minLength: 8)
                }
                .font(.callout)
                .padding(.vertical, 5)
                .padding(.horizontal, 9)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.vertical, 3)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.secondary.opacity(0.25)))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
    }
    #endif

    #if PRODUCTION_PANEL
    private static var previewHeldWarning: RouteNotice {
        let reason = L10n.text("%1$@: error %2$d (0x%3$@).", L10n.text("Unsupported tap buffer layout"), -2, "fffffffe")
        return RouteNotice(L10n.text("Processing paused: %@ Source mute requested; restore defaults manually if needed.", reason),
                           display: .failure(revision: 1, selectedOutputUID: "offline", evidence: .unspecified),
                           safetyEvidence: .sourceMuteRequested)
    }

    private static func issueFixture(warning: RouteNotice?, volume: Double) -> some View {
        let model = MixerModel()
        model.showRouteIssues = false
        model.testRowIssue = warning
        let output = model.devices[0].name
        let fixture = SystemOutputReading(device: SystemOutputDevice(objectID: 1, uid: "preview-speaker"),
                                          name: output, volume: volume, muted: false)
        let systemOutput = SystemOutputModel(backend: PreviewSystemOutputBackend(
            reading: fixture, options: [SystemOutputOption(uid: fixture.device.uid, name: output)]
        ))
        systemOutput.start()
        return MixerPanel(previewModel: model, width: 520, draft: nil, search: nil, previewSystemOutput: systemOutput)
    }
    #endif

    private static func issueBoard(_ images: [NSImage]) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 5) {
                Text("AppMixer · 应用行警告").font(.system(size: 30, weight: .semibold))
                Text("生产 SwiftUI 面板和详情弹层 · 模拟数据离屏渲染")
                    .font(.system(size: 14)).foregroundStyle(.secondary)
            }
            ForEach(0..<2) { index in
                HStack(alignment: .top, spacing: 18) {
                    card("固定行高", detail: index == 0 ? "简体中文 · 浅色" : "English · 深色",
                         image: images[index * 2], headline: true)
                    card("点击感叹号查看", detail: "", image: images[index * 2 + 1], headline: true)
                }
            }
        }
        .foregroundStyle(Color(red: 0.12, green: 0.15, blue: 0.20))
        .padding(24)
        .background(Color(red: 0.93, green: 0.95, blue: 0.97))
    }

    private static func systemOutputBoard(before: String, after: String) -> some View {
        let cases = [("可调音量与静音 · 简体中文／浅色", "available"), ("固定电平输出 · English／深色", "fixed")]
        return VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 5) {
                Text("AppMixer · 选择系统输出").font(.system(size: 30, weight: .semibold))
                Text("生产 SwiftUI 离屏渲染 · 模拟数据 · 展开的菜单为同数据示意")
                    .font(.system(size: 14)).foregroundStyle(.secondary)
            }
            ForEach(cases, id: \.1) { title, key in
                VStack(alignment: .leading, spacing: 7) {
                    Text(title).font(.system(size: 17, weight: .semibold))
                    HStack(alignment: .top, spacing: 16) {
                        card("调整前", detail: "", image: NSImage(contentsOfFile: "\(before)/\(key).png")!, headline: false)
                        card(previewVersion, detail: "", image: NSImage(contentsOfFile: "\(after)/\(key).png")!, headline: true)
                    }
                }
            }
        }
        .foregroundStyle(Color(red: 0.12, green: 0.15, blue: 0.20))
        .padding(24)
        .background(Color(red: 0.93, green: 0.95, blue: 0.97))
    }

    private static func reviewBoard(before: String, after: String) -> some View {
        let cases = [
            ("普通列表与固定项", "normal-en-light"),
            ("异常与流活动", "activity-zh-dark"),
            ("查找结果", "query-en-dark"),
            ("查找无匹配", "empty-zh-light"),
            ("新建音量场景", "scene-create-zh-light"),
            ("确认场景变化", "scene-plan-en-dark")
        ]
        return VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 5) {
                Text("AppMixer · 界面复盘").font(.system(size: 30, weight: .semibold))
                Text("生产 SwiftUI · 同组模拟数据离屏渲染 · 非运行截图")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
            }
            ForEach(cases, id: \.1) { title, key in
                let beforeImage = NSImage(contentsOfFile: "\(before)/\(key).png")!
                let afterImage = NSImage(contentsOfFile: "\(after)/\(key).png")!
                VStack(alignment: .leading, spacing: 7) {
                    Text(title).font(.system(size: 17, weight: .semibold))
                    HStack(alignment: .top, spacing: 16) {
                        card("调整前", detail: "", image: beforeImage, headline: false)
                            .frame(width: 520, alignment: .leading)
                        card("调整后 · \(previewVersion)", detail: "", image: afterImage, headline: true)
                            .frame(width: 520, alignment: .leading)
                    }
                }
            }
        }
        .foregroundStyle(Color(red: 0.12, green: 0.15, blue: 0.20))
        .padding(24)
        .background(Color(red: 0.93, green: 0.95, blue: 0.97))
    }

    private static func board(_ images: [NSImage], mode: String) -> some View {
        let scenes = mode == "compose-scenes"
        let search = mode == "compose-search"
        let activity = mode == "compose-activity"
        let title = scenes ? "音量场景" : search ? "查找 App" : activity ? "音频流活跃" : "Compact"
        return VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 7) {
                Text("AppMixer · \(title)")
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(Color(red: 0.12, green: 0.15, blue: 0.20))
                Text(boardSubtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(Color(red: 0.30, green: 0.35, blue: 0.42))
            }
            #if PRODUCTION_PANEL
            if scenes {
                card("\(previewVersion) · 场景预览", detail: "简体中文 · 浅色", image: images[0], headline: true)
                card("\(previewVersion) · 场景预览", detail: "English · 深色", image: images[1], headline: true)
            } else if search {
                card("\(previewVersion) · 匹配结果", detail: "简体中文 · 浅色", image: images[0], headline: true)
                card("\(previewVersion) · 无匹配", detail: "English · 深色", image: images[1], headline: true)
            } else if activity {
                card("\(previewVersion) · 行内音频流活动", detail: "简体中文 · 浅色", image: images[0], headline: true)
                card("\(previewVersion) · 行内音频流活动", detail: "English · 深色", image: images[1], headline: true)
            } else {
                card("\(previewVersion) · 生产面板", detail: "简体中文 · 浅色 · 680 pt", image: images[0], headline: true)
                card("\(previewVersion) · 生产面板", detail: "English · 深色 · 520 pt · 未提交草稿", image: images[1], headline: true)
            }
            #else
            card("上一轮 · 名称列图钉状态", detail: "简体中文 · 浅色 · 680 pt", image: images[0], headline: false)
            card("已确认 · 行首图钉按钮", detail: "简体中文 · 浅色 · 680 pt", image: images[1], headline: true)
            card("上一轮 · 名称列图钉状态", detail: "English · 深色 · 520 pt", image: images[2], headline: false)
            card("已确认 · 行首图钉按钮", detail: "English · 深色 · 520 pt", image: images[3], headline: true)
            #endif
        }
        .padding(28)
        .frame(width: 752, alignment: .leading)
        .background(Color(red: 0.93, green: 0.95, blue: 0.97))
    }

    private static var previewVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    private static var boardSubtitle: String {
        #if PRODUCTION_PANEL
        "\(previewVersion) 生产 SwiftUI 视图 · 模拟数据离屏渲染 · 非运行截图"
        #else
        "行首图钉 · 原生 SwiftUI 离屏对照 · 模拟数据，非实际应用截图"
        #endif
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
