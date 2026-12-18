import AppKit
import SwiftUI
import Combine

struct AudioApp: Identifiable {
    let id: String
    let name: String
    var url: URL? = nil
    var active = true
    var processes: [UInt32] { active ? [1] : [] }
    var sourceDevices: Set<UInt32> = []
    var controllable = true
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
    var apps: [AudioApp]
    let devices: [OutputDevice]
    #if PRODUCTION_PANEL
    let activeRouteIDs: Set<String> = ["safari", "music"]
    #else
    let activeRouteIDs: Set<String> = ["safari", "quicktime"]
    #endif
    let globalError: String? = nil
    let defaultID: UInt32 = 1
    var enabled = false
    #if PRODUCTION_PANEL
    @Published var appearance = MixerAppearance()
    var showIntroduction = false
    func dismissIntroduction() {}
    func rowState(for app: AudioApp, issue: MixerRowIssue?) -> MixerRowState {
        let pref = preference(app)
        return .resolve(issue: issue, customized: pref.customized, enabled: enabled, current: true,
                        blocked: false, rendering: activeRouteIDs.contains(app.id), muted: pref.muted,
                        online: app.active,
                        zeroVolume: pref.volume == 0, safetyEvidence: routeNotice(for: app)?.safetyEvidence)
    }
    var previewMemoryIDs: Set<String> = []
    func remembersVolume(for app: AudioApp) -> Bool { previewMemoryIDs.contains(app.id) }
    func rememberedVolume(for app: AudioApp, on device: OutputDevice) -> Double? { nil }
    func recallOption(for app: AudioApp) -> (device: OutputDevice, volume: Double)? { nil }
    func selectOutput(_ device: OutputDevice?, for app: AudioApp) {}
    func recall(_ device: OutputDevice, volume: Double, for app: AudioApp) {}
    func toggleMemory(for app: AudioApp) {}
    #endif
    #if PRODUCTION_PANEL
    var softwareVolumes: [String: SoftwareVolumePreference] = [:]
    var softwareOutput: SoftwareOutputState?
    func enableSoftwareOutput(uid: String) {}
    func disableSoftwareOutput(token: SystemOutputToken) {}
    func changeSoftwareOutput(_ change: SystemOutputChange, token: SystemOutputToken) {}
    #endif
    @Published private(set) var liveMetersEnabled = false
    var showMeterPermissionGuidance = false
    var hasUnidentifiedWebAudio = false
    let meterBands = CurrentValueSubject<[String: [Float]], Never>([:])
    let meterPeaks = CurrentValueSubject<[String: Float], Never>([:])
    func setMeterPanelVisible(_ visible: Bool) {}
    func toggleLiveMeters() { liveMetersEnabled.toggle() }
    @Published var needsConsent = false
    #if PRODUCTION_PANEL
    @Published private var pinnedAppIDs: Set<String> = ["quicktime", "archive"]
    #else
    @Published private var pinnedAppIDs: Set<String> = ["archive"]
    #endif

    init(previewOutputName: String? = nil, reference: Bool = false, longDevice: Bool = false) {
        #if PRODUCTION_PANEL
        let chinese = Bundle.main.preferredLocalizations.first == "zh-Hans"
        let music = longDevice ? (chinese ? "音乐制作工作台" : "Studio Player") : (chinese ? "音乐" : "Music")
        let archive = chinese ? "媒体归档工作台与很长的应用名" : "Archive Workspace with a Very Long Name"
        let speakers = chinese ? "Mac mini 扬声器" : "Mac mini Speakers"
        #else
        let music = L10n.text("Preview Music")
        let archive = L10n.text("Preview Long Application Name")
        let speakers = L10n.text("Preview Built-in Speakers")
        #endif
        let fixtures = [
            AudioApp(id: "safari", name: "Safari", url: URL(fileURLWithPath: "/Applications/Safari.app").resolvingSymlinksInPath()),
            AudioApp(id: "music", name: music, url: URL(fileURLWithPath: "/System/Applications/Music.app")),
            AudioApp(id: "quicktime", name: "QuickTime Player", url: URL(fileURLWithPath: "/System/Applications/QuickTime Player.app")),
            AudioApp(id: "archive", name: archive, active: false)
        ]
        #if PRODUCTION_PANEL
        if reference {
            apps = [fixtures[0], fixtures[1],
                    AudioApp(id: "chat", name: chinese ? "微信" : "WeChat", url: URL(fileURLWithPath: "/Applications/WeChat.app")),
                    AudioApp(id: "player", name: "QuickTime", url: fixtures[2].url)]
            pinnedAppIDs = ["safari"]
        } else { apps = [fixtures[2], fixtures[3], fixtures[0], fixtures[1]] }
        #else
        apps = fixtures
        #endif
        devices = [OutputDevice(id: 1, uid: previewOutputName == nil ? "speaker" : "preview-display",
                                name: previewOutputName ?? speakers)]
                  + (previewOutputName == "DELL U2520DR" ? [OutputDevice(id: 2, uid: "speaker", name: longDevice ? "Studio Monitor USB 2" : speakers)] : [])
    }

    #if PRODUCTION_PANEL
    var processOutputActivity: ProcessOutputActivity?
    var showRouteIssues = true
    var previewHoveredID: String?
    var showOutputComparison = false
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
        #if PRODUCTION_PANEL
        if let trackedVolume { return Preference(volume: trackedVolume) }
        if showOutputComparison && apps.first?.id == "safari" {
            switch app.id {
            case "safari": return Preference(volume: 65)
            case "music": return Preference(volume: 38, outputUID: "speaker")
            case "chat": return Preference(volume: 0, muted: true)
            default: return Preference(volume: 82)
            }
        }
        if showOutputComparison {
            if app.id == "safari" { return Preference(volume: 0) }
            if app.id == "music" { return Preference(volume: 35, outputUID: "speaker") }
        }
        #endif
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
        case "quicktime": return showRouteIssues ? Preference(outputUID: "speaker") : Preference()
        #endif
        default: return Preference()
        }
    }

    func isOfflineFavorite(_ app: AudioApp) -> Bool { isPinned(app) && !app.active }
    func isPinned(_ app: AudioApp) -> Bool { pinnedAppIDs.contains(app.id) }
    func edit(_ app: AudioApp, _ change: (inout Preference) -> Void) {}
    func reset(_ app: AudioApp) {}
    func resetVolume(_ app: AudioApp) {}
    #if PRODUCTION_PANEL
    let canUndoAudioChange = false
    let isSceneUndoPending = false
    var ignoredApps = ["com.example.Player": "Music Player", "org.example.Stream": "Stream"]
    var managedApps: [ManagedApp] {
        guard !ignoredApps.isEmpty else { return [] }
        return ManagedApp.sorted([
            ManagedApp(id: "com.apple.Safari", name: "Safari", ignored: false, pinned: true,
                       remembersVolume: true, outputUID: "usb", outputName: "Studio Monitor USB 2"),
            ManagedApp(id: "com.apple.Music", name: "Music", ignored: false, pinned: false,
                       remembersVolume: true, outputUID: nil, outputName: nil),
            ManagedApp(id: "org.example.Stream", name: "Stream", ignored: true, pinned: false,
                       remembersVolume: false, outputUID: nil, outputName: nil)
        ])
    }
    func unpinSavedApp(_ id: String) {}
    func forgetSavedVolumes(_ id: String) {}
    func followSystemForSavedApp(_ id: String, replacing uid: String) {}
    func restoreIgnoredApp(_ id: String) {}
    func ignore(_ app: AudioApp) {}
    let sceneChangePending = false
    let canRetryCurrentRowIssue = false

    var sceneAppList: SceneAppList {
        SceneAppList(candidates: sceneCandidates, primaryIDs: ["music", "safari"])
    }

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

    @Published var hasManualOrder = false
    private var originalApps: [AudioApp]?
    func moveApp(_ id: String, relativeTo anchor: String, after: Bool, snapshot: [AudioApp]) {
        if originalApps == nil { originalApps = apps }
        let app = apps.remove(at: apps.firstIndex { $0.id == id }!)
        apps.insert(app, at: apps.firstIndex { $0.id == anchor }! + (after ? 1 : 0))
        hasManualOrder = true
    }
    func resetAppOrder() {
        if let originalApps { apps = originalApps }
        originalApps = nil
        hasManualOrder = false
    }
    var openedApps: [String] = []
    func openApplication(_ id: String) async -> Bool {
        openedApps.append(id)
        return true
    }
    @Published var trackedVolume: Double?
    var edits: [Double] = []
    var editedIDs: [String] = []
    var ended = 0
    var mutes: [String] = []
    func beginVolumeGesture(for app: AudioApp) -> UUID? { UUID() }
    func endVolumeGesture(_ gesture: UUID) { ended += 1 }
    func setVolume(for app: AudioApp, to value: Double, gesture: UUID? = nil) {
        editedIDs.append(app.id)
        edits.append(value)
        if trackedVolume != nil { trackedVolume = value }
    }
    func toggleMute(for app: AudioApp) { mutes.append(app.id) }
    func undoAudioChange(onSceneRejected: @escaping @MainActor () -> Void = {}) {}
    #endif
    func togglePinned(_ app: AudioApp) {
        if pinnedAppIDs.remove(app.id) == nil {
            pinnedAppIDs.insert(app.id)
        }
    }
    func toggleEnabled() {}
    func deferConsent() {}
    func retry() {}
    func retryAll() {}
    func retry(appID: String) {}
    func copyDiagnostics() {}
}

#if PRODUCTION_PANEL
@MainActor final class PreviewSystemOutputBackend: SystemOutputBackend {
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
    private(set) var writes: [SystemOutputChange] = []
    func write(_ change: SystemOutputChange, to device: SystemOutputDevice, epoch: UInt64) -> Bool {
        writes.append(change)
        return false
    }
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
            .accessibilityLabel(L10n.text("MixGlide Actions"))
            .help(L10n.text("MixGlide Actions"))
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
    #if PRODUCTION_PANEL
    private static func findWheel(_ view: NSView) -> MixerVolumeWheel.WheelView? {
        if let wheel = view as? MixerVolumeWheel.WheelView { return wheel }
        return view.subviews.lazy.compactMap(findWheel).first
    }

    // Each target gets a fresh host without a warm-up click. A menu that immediately dismisses fails.
    private static func verifyFirstMenuClick(_ target: String) throws {
        let stacked = target == "classic-long-badge"
        let badge = target.hasSuffix("badge")
        let navigation = target == "status-navigation-wait"
        let model = MixerModel(previewOutputName: badge ? "DELL U2520DR" : nil,
                               reference: badge || navigation, longDevice: stacked)
        if target == "status-classic-slider" {
            model.apps = [model.apps[0]]
            model.trackedVolume = 100
        }
        if target == "status-order" {
            let count = Int((NSScreen.screens.map { $0.visibleFrame.height }.max() ?? 900) / 46) + 5
            model.apps = (0..<count).map { AudioApp(id: "row-\($0)", name: "Player \($0)") }
        }
        if stacked { model.toggleLiveMeters() }
        if target.hasSuffix("header-empty") { model.apps.removeAll() }
        model.enabled = true
        model.showRouteIssues = false
        model.showOutputComparison = badge
        if target.contains("classic") { model.appearance.layout = .classic }
        let reading = SystemOutputReading(device: SystemOutputDevice(objectID: 1, uid: "speaker"),
                                          name: "Speakers", volume: 0.42, muted: false)
        let backend = PreviewSystemOutputBackend(reading: reading, options: [
            SystemOutputOption(uid: "speaker", name: "Speakers"), SystemOutputOption(uid: "other", name: "Other")
        ])
        let output = SystemOutputModel(backend: backend)
        output.start()
        defer { output.stop() }
        let panel = MixerPanel(previewModel: model, width: model.appearance.layout.panelWidth,
                               draft: nil, previewSystemOutput: output)
        let host: NSView
        let size: CGSize
        let window: NSWindow
        let previousApp = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let status = target.hasPrefix("status-") ? NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength) : nil
        if let button = status?.button {
            button.title = "…"
            // Wait for the system to place the status item, before opening the panel.
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))
            let shown = MixerStatusPanel(anchor: button)
            shown.show(panel)
            guard shown.isVisible, let view = shown.contentViewController?.view else { exit(1) }
            host = view
            size = view.bounds.size
            print("Status panel", shown.frame, "content", size)
            guard size.width == model.appearance.layout.panelWidth, let previousApp,
                  previousApp != ProcessInfo.processInfo.processIdentifier else {
                print("FAIL: expected a fully laid out panel over another foreground application")
                exit(1)
            }
            window = shown
            if target.hasSuffix("-wait") { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4)) }
        } else {
            precondition(status == nil)
            host = NSHostingView(rootView: panel)
            size = host.fittingSize
            window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -6000, y: -6000), size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            window.alphaValue = 0
            window.orderBack(nil)
        }
        defer {
            if let status {
                if window.isVisible { window.close() }
                NSStatusBar.system.removeStatusItem(status)
            } else {
                window.orderOut(nil)
            }
        }
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        if target.hasSuffix("mute-edge") {
            func sliderFrame(_ view: NSView) -> CGRect? {
                if view is NSSlider { return view.convert(view.bounds, to: nil) }
                for child in view.subviews {
                    if let rect = sliderFrame(child) { return rect }
                }
                return nil
            }
            guard let original = sliderFrame(host) else { print("FAIL: missing output slider"); exit(1) }
            for (enabled, warning) in [(true, false), (true, true), (false, false), (true, false)] {
                model.showMeterPermissionGuidance = warning
                if model.liveMetersEnabled != enabled { model.toggleLiveMeters() }
                else { model.objectWillChange.send() }
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
                guard sliderFrame(host) == original else { print("FAIL: Live Levels moved the output slider"); exit(1) }
            }
            print("PASS: stable output slider", target, original)
        }
        if target == "status-order", let mixer = window as? MixerStatusPanel {
            for detached in [false, true] {
                model.appearance.layout = detached ? .classic : .capsule
                mixer.setDetached(detached)
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
                let layout = model.appearance.layout
                guard let wheel = findWheel(host), let offset = wheel.input?.offset else { exit(1) }
                let viewport = wheel.convert(wheel.bounds, to: nil)
                // Switching layouts can leave a partial row at the bottom. Grab a fully visible name.
                let index = detached ? Int(floor((offset + viewport.height) / layout.rowHeight)) - 1 : 0
                let start = viewport.maxY + offset - (CGFloat(index) + 0.5) * layout.rowHeight
                let end = detached ? viewport.maxY - 4 : viewport.minY + 4
                let id = model.apps[index].id
                func send(_ type: NSEvent.EventType, _ y: CGFloat) {
                    let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: 90, y: y),
                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                    window.sendEvent(event)
                    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
                }
                send(.leftMouseDown, start)
                send(.leftMouseDragged, (start + end) / 2)
                send(.leftMouseDragged, end)
                let edge = detached ? 0 : CGFloat(model.apps.count) * layout.rowHeight - viewport.height
                for _ in 0..<100 {
                    if let current = wheel.input?.offset, abs(current - edge) < 1 { break }
                    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
                }
                send(.leftMouseUp, end)
                guard (detached ? model.apps.first : model.apps.last)?.id == id, model.hasManualOrder,
                      model.edits.isEmpty, model.mutes.isEmpty, model.openedApps.isEmpty, backend.writes.isEmpty else {
                    print("FAIL: edge scroll", layout, window.frame, model.apps.map(\.id)); exit(1)
                }
                print("PASS: reorder beyond viewport", layout, detached)
            }
            return
        }
        if target == "status-classic-slider" {
            let y = model.appearance.layout.verticalInset + model.appearance.layout.rowHeight / 2
            func send(_ type: NSEvent.EventType, _ x: CGFloat, _ dy: CGFloat = 0) {
                let point = CGPoint(x: x, y: y + dy)
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                window.sendEvent(event)
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.04))
            }
            func switchLayout(to layout: MixerAppearance.Layout) {
                let frame = window.frame
                let detached = (window as? MixerStatusPanel)?.placement.detached == true
                let point = CGPoint(x: frame.width - (model.appearance.layout == .classic ? 35 : 30),
                                    y: frame.height - (detached ? PanelPlacement.gripHeight + 26 : 32))
                guard let button = host.hitTest(host.superview?.convert(point, from: nil) ?? point) as? NSPopUpButton
                else { print("FAIL: missing header button", point); exit(1) }
                NotificationCenter.default.post(name: NSPopUpButton.willPopUpNotification, object: button)
                let title = layout == .classic ? L10n.text("Switch to Classic Layout") : L10n.text("Switch to Capsule Layout")
                guard let menu = button.menu else { exit(1) }
                menu.update()
                let index = menu.indexOfItem(withTitle: title)
                guard index >= 0 else { print("FAIL: missing layout action", title); exit(1) }
                menu.performActionForItem(at: index)
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
                guard model.appearance.layout == layout, window.isVisible, window.frame.width == layout.panelWidth,
                      window.frame.maxY == frame.maxY, (window as? MixerStatusPanel)?.placement.detached == detached,
                      model.edits.isEmpty, model.trackedVolume == 100 else {
                    print("FAIL: layout switch", title, frame, window.frame); exit(1)
                }
                print("PASS: layout switch", title, detached, window.frame)
            }
            for dy: CGFloat in [0, 9, -9, 13, -13] {
                if dy == 13 {
                    (window as? MixerStatusPanel)?.setDetached(true)
                    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
                }
                if dy == 9 || dy == 13 {
                    switchLayout(to: .capsule)
                    switchLayout(to: .classic)
                }
                let previous = model.ended
                send(.leftMouseDown, 397, dy)
                guard model.trackedVolume == 100 else { print("FAIL: thumb jumped on press"); exit(1) }
                for x: CGFloat in [370, 330, 260, 350, 425] { send(.leftMouseDragged, x, dy) }
                send(.leftMouseUp, 425, dy)
                guard model.edits.count >= 5, model.edits.contains(0), model.edits.last == 100,
                      model.ended == previous + 1, Set(model.editedIDs) == ["quicktime"],
                      model.mutes.isEmpty, model.openedApps.isEmpty, backend.writes.isEmpty else {
                    print("FAIL: classic slider", dy, model.edits, model.ended, model.editedIDs)
                    exit(1)
                }
                print("PASS: classic slider drag", dy, model.edits)
                model.edits.removeAll()
            }
            return
        }
        if navigation {
            // Exercise the header's default focus using only the preview mixer.
            func arrow(_ code: UInt16, _ key: String, modifiers: NSEvent.ModifierFlags = []) {
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    let event = NSEvent.keyEvent(with: type, location: .zero,
                        modifierFlags: modifiers.union([.numericPad, .function]),
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, characters: key, charactersIgnoringModifiers: key,
                        isARepeat: false, keyCode: code)!
                    NSApp.sendEvent(event)
                    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.065))
                }
            }
            arrow(125, "\u{F701}") // down to Music
            // Drag Chat while Music still owns the keyboard selection.
            let y = model.appearance.layout.verticalInset + 1.5 * model.appearance.layout.rowHeight
            func drag(_ type: NSEvent.EventType, _ dy: CGFloat) {
                let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: 80, y: y + dy),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                window.sendEvent(event)
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
            }
            drag(.leftMouseDown, 0)
            drag(.leftMouseDragged, 40)
            precondition(findWheel(host)?.input?.blocked == true)
            arrow(123, "\u{F702}")
            arrow(125, "\u{F701}")
            arrow(53, "\u{1b}")
            drag(.leftMouseUp, 40)
            precondition(window.isVisible && !model.hasManualOrder && model.edits.isEmpty)
            print("PASS: dragging blocks keyboard changes to another row and Esc restores navigation")
            arrow(123, "\u{F702}", modifiers: .shift)
            arrow(123, "\u{F702}") // left by one step
            guard model.editedIDs == ["music"], model.edits == [34], model.ended == 1,
                  backend.writes.isEmpty else {
                print("FAIL: header keyboard navigation", model.editedIDs, model.edits)
                exit(1)
            }
            print("PASS: header arrow keys select and adjust only the intended preview app")
            return
        }
        let point: CGPoint
        switch target {
        case "mute", "mute-edge", "classic-mute-edge":
            let classic = target.contains("classic")
            let inset: CGFloat = target == "mute" ? 70 : (classic ? 65 : 60)
            point = CGPoint(x: size.width - inset, y: size.height - 26)
        case "status-header", "status-classic-header", "status-header-wait", "status-classic-header-wait":
            point = host.convert(CGPoint(x: size.width - (target.contains("classic") ? 35 : 30), y: host.isFlipped ? 32 : size.height - 32), to: nil)
        case "row", "classic": point = CGPoint(x: target == "classic" ? 253 : size.width - 94, y: model.appearance.layout.verticalInset + 1.5 * model.appearance.layout.rowHeight)
        case "classic-long-badge":
            point = CGPoint(x: 120, y: model.appearance.layout.verticalInset + 2.5 * model.appearance.layout.rowHeight - 10)
        case "badge", "classic-badge":
            point = CGPoint(x: target == "badge" ? 315 : 210,
                            y: model.appearance.layout.verticalInset + 2.5 * model.appearance.layout.rowHeight)
        case "output": point = CGPoint(x: 86, y: size.height - 26)
        case "header-empty": point = CGPoint(x: size.width - 40, y: size.height - 16)
        case "classic-header-empty": point = CGPoint(x: size.width - 25, y: size.height - 36)
        default: point = CGPoint(x: size.width - 30, y: size.height - 26)
        }
        @MainActor final class Tracker: NSObject {
            var undoVisible = false
            var began = false
            var stayedOpen = false
            var settingsShortcut: String?
            var detachMenu: NSMenu?
            weak var trackingMenu: NSMenu?
            @objc func ended(_ note: Notification) {
                if note.object as? NSMenu === trackingMenu { trackingMenu = nil }
            }
            @objc func started(_ note: Notification) {
                guard let menu = note.object as? NSMenu else { return }
                began = true
                trackingMenu = menu
                // A real menu must stay open long enough to select an item.
                let timer = Timer(timeInterval: 0.6, target: self, selector: #selector(checkMenu),
                                  userInfo: nil, repeats: false)
                RunLoop.main.add(timer, forMode: .eventTracking)
            }
            @objc func checkMenu() {
                guard let menu = trackingMenu else { return }
                if menu.item(withTitle: L10n.text("Switch to Floating Window")) != nil { detachMenu = menu }
                let settings = menu.item(withTitle: L10n.text("Settings…"))
                if settings?.isEnabled == true { settingsShortcut = settings?.keyEquivalent }
                undoVisible = menu.item(withTitle: L10n.text("Undo Last Adjustment"))?.isHidden == false
                stayedOpen = true
                menu.cancelTracking()
            }
        }
        let tracker = Tracker()
        NotificationCenter.default.addObserver(tracker, selector: #selector(Tracker.started(_:)),
                                               name: NSMenu.didBeginTrackingNotification, object: nil)
        NotificationCenter.default.addObserver(tracker, selector: #selector(Tracker.ended(_:)),
                                               name: NSMenu.didEndTrackingNotification, object: nil)
        defer { NotificationCenter.default.removeObserver(tracker) }
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        // sendEvent and hitTest bypass WindowServer's choice of destination.
        // Check the real window at the dots, their padding and the header gap.
        func verifyWindowTarget(detached: Bool) {
            let frame = window.frame
            let center = CGPoint(x: frame.maxX - (target.contains("classic") ? 35 : 30), y: frame.maxY - (detached ? PanelPlacement.gripHeight : 6) - 26)
            for dx in [-13, -7, 0, 7, 13] {
                for dy in [-13, -7, 0, 7, 13] {
                    let p = CGPoint(x: center.x + CGFloat(dx), y: center.y + CGFloat(dy))
                    guard NSWindow.windowNumber(at: p, belowWindowWithWindowNumber: 0) == window.windowNumber else {
                        print("FAIL: menu click would reach another window", detached, dx, dy)
                        exit(1)
                    }
                }
            }
            let gap = CGPoint(x: frame.midX, y: center.y - 20)
            guard NSWindow.windowNumber(at: gap, belowWindowWithWindowNumber: 0) == window.windowNumber else {
                print("FAIL: mixer header gap lets clicks through"); exit(1)
            }
            print("PASS: window owns menu and header gap", detached ? "floating" : "anchored")
        }
        // Preserve the immediate first-click case without waiting for composition.
        if target.hasSuffix("header-wait") { verifyWindowTarget(detached: false) }
        let down = event(.leftMouseDown)
        let hit = host.hitTest(host.superview?.convert(point, from: nil) ?? point)
        if target.contains("header") {
            // Check the actual AppKit hit target, including the space next to mute.
            let classic = target.contains("classic")
            let center = size.width - (classic ? 35 : 30)
            let y = size.height - (status == nil ? 26 : 32)
            guard let button = hit as? NSPopUpButton,
                  button.convert(button.bounds, to: nil) == CGRect(x: center - 14, y: y - 14, width: 28, height: 28) else {
                print("FAIL: unexpected native menu bounds", hit as Any)
                exit(1)
            }
            for offset in -60...29 {
                let p = CGPoint(x: center + CGFloat(offset) + 0.5, y: y)
                let receiver = host.hitTest(host.superview?.convert(p, from: nil) ?? p)
                guard (receiver === button) == (-14..<14).contains(offset) else {
                    print("FAIL: menu hit at unexpected offset", target, offset)
                    exit(1)
                }
            }
        }
        let accepts = hit?.acceptsFirstMouse(for: down) == true
        print("First click", target, point, "key", window.isKeyWindow, "accepts", accepts)
        NSApp.postEvent(event(.leftMouseUp), atStart: true)
        window.sendEvent(down)
        // A row's drag recognizer defers the click until mouse-up. Unlike
        // NSApp.run(), this isolated harness has no outer event pump.
        if let up = NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) {
            window.sendEvent(up)
        }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
        if status != nil {
            guard window.isVisible, window.styleMask.contains(.nonactivatingPanel),
                  previousApp == NSWorkspace.shared.frontmostApplication?.processIdentifier else {
                print("FAIL: panel disappeared or foreground application changed")
                exit(1)
            }
        }
        if target.contains("mute") {
            guard !tracker.began, backend.writes == [.mute(true)] else {
                print("FAIL: expected only one simulated mute", target, tracker.began, backend.writes)
                exit(1)
            }
            print("PASS: first click muted only", target)
            return
        }
        guard accepts, tracker.stayedOpen,
              !target.contains("header") || (tracker.undoVisible && tracker.settingsShortcut == ","),
              model.edits.isEmpty, model.mutes.isEmpty else {
            print("FAIL: first click", target, tracker.stayedOpen, tracker.undoVisible, tracker.settingsShortcut as Any)
            exit(1)
        }
        if target.hasPrefix("status-"), target.hasSuffix("-header"), let floating = window as? MixerStatusPanel {
            guard let menu = tracker.detachMenu else { print("FAIL: missing detach action"); exit(1) }
            let anchored = window.frame
            menu.performActionForItem(at: menu.indexOfItem(withTitle: L10n.text("Switch to Floating Window")))
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
            guard floating.placement.detached, window.level == .floating,
                  window.collectionBehavior.contains(.canJoinAllSpaces), window.frame.height > anchored.height else {
                print("FAIL: menu did not detach mixer", window.frame); exit(1)
            }
            verifyWindowTarget(detached: true)
            func send(_ type: NSEvent.EventType, _ p: CGPoint) {
                let event = NSEvent.mouseEvent(with: type, location: window.convertPoint(fromScreen: p),
                                               modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                               clickCount: 1, pressure: 1)!
                window.sendEvent(event)
            }
            let inset = PanelGrip.sideInset
            let width: CGFloat = 28
            let top = window.frame.maxY - 2
            let closeX = window.frame.minX + inset
            let returnX = window.frame.maxX - inset - width
            let pinX = returnX - width
            // Sample every point in the declared hit boxes, including the
            // corners outside the smaller circular hover highlight.
            for (name, left) in [("close", closeX), ("pin", pinX), ("return", returnX)] {
                for y in 0..<24 {
                    for x in 0..<Int(width) {
                        let point = CGPoint(x: left + CGFloat(x) + 0.5, y: top - CGFloat(y) - 0.5)
                        guard NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == window.windowNumber else {
                            print("FAIL: floating control click-through", target, name, x, y)
                            exit(1)
                        }
                    }
                }
            }
            print("PASS: window owns all three 28 × 24 floating controls", target)
            func clickGrip(_ point: CGPoint) {
                send(.leftMouseDown, point)
                send(.leftMouseUp, point)
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
            }
            if target == "status-classic-header" {
                clickGrip(CGPoint(x: closeX + 1, y: top - 1))
                guard !window.isVisible else { print("FAIL: outer corner did not close mixer"); exit(1) }
                print("PASS: first click opened", target, "and outer corner closed floating mixer")
                return
            }
            let detachedFrame = window.frame
            clickGrip(CGPoint(x: pinX + 1, y: top - 1))
            guard window.level == .normal, floating.placement.detached, window.frame == detachedFrame else {
                print("FAIL: pin should only lower the window level"); exit(1)
            }
            let cover = NSWindow(contentRect: detachedFrame, styleMask: .borderless,
                                 backing: .buffered, defer: false)
            defer { cover.orderOut(nil) }
            for fraction in [1.0, 0.25, 0.20] {
                var rect = detachedFrame
                rect.size.width *= fraction
                if fraction == 0.20 { rect.origin.x += detachedFrame.width * 0.15 }
                cover.setFrame(rect, display: true)
                cover.orderFrontRegardless()
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
                let point = CGPoint(x: rect.midX, y: rect.midY)
                guard NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == cover.windowNumber else {
                    print("FAIL: could not cover the floating mixer"); exit(1)
                }
                floating.recallOrClose()
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
                guard window.isVisible, window.level == .normal, window.frame == detachedFrame,
                      NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == window.windowNumber else {
                    print("FAIL: recall must raise the existing mixer without pinning or moving it"); exit(1)
                }
            }
            cover.orderOut(nil)
            print("PASS: full and partial coverage recall at normal window level")
            let origin = CGPoint(x: window.frame.midX, y: window.frame.maxY - 14)
            let moved = CGPoint(x: origin.x, y: origin.y - 60)
            send(.leftMouseDown, origin)
            send(.leftMouseDragged, moved)
            send(.leftMouseUp, moved)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
            let dragged = window.frame
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
            floating.closeIfTransient()
            guard window.isVisible, window.frame == dragged, dragged.maxY == moved.y + 14,
                  model.edits.isEmpty, backend.writes.isEmpty else {
                print("FAIL: drag, volume isolation or Space change", anchored, dragged, window.frame); exit(1)
            }
            clickGrip(CGPoint(x: dragged.maxX - inset - 1.5 * width, y: dragged.maxY - 14))
            guard window.level == .floating, floating.placement.detached, window.frame == dragged else {
                print("FAIL: pin should only raise the window level"); exit(1)
            }
            let apps = model.apps
            model.objectWillChange.send()
            model.apps.removeAll()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
            guard window.frame.maxY == dragged.maxY, window.frame.height < dragged.height else {
                print("FAIL: floating panel lost its position"); exit(1)
            }
            model.objectWillChange.send()
            model.apps = apps
            clickGrip(CGPoint(x: window.frame.maxX - inset - 1, y: window.frame.maxY - 3))
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
            guard window.frame == anchored, window.level == .statusBar else {
                print("FAIL: return button did not restore anchor", anchored, window.frame); exit(1)
            }
            print("PASS: detach, lower, drag, raise, Space change, resizing and return to status item")
        }
        if status != nil {
            let before = window.frame
            model.objectWillChange.send()
            model.apps.removeAll()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
            guard window.frame.height < before.height, window.frame.maxY == before.maxY else {
                print("FAIL: resizing must preserve the anchor", before, window.frame)
                exit(1)
            }
            verifyWindowTarget(detached: false)
            if target.hasSuffix("-wait") {
                // A Space switch should dismiss the panel only after the last submenu ends.
                let parent = NSMenu(), child = NSMenu()
                let center = NotificationCenter.default
                center.post(name: NSMenu.didBeginTrackingNotification, object: parent)
                center.post(name: NSMenu.didBeginTrackingNotification, object: child)
                NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
                center.post(name: NSMenu.didEndTrackingNotification, object: child)
                guard window.isVisible else { print("FAIL: parent menu interrupted"); exit(1) }
                center.post(name: NSMenu.didEndTrackingNotification, object: parent)
            } else {
                window.cancelOperation(nil)
            }
            guard !window.isVisible else { print("FAIL: panel remained open after dismissal"); exit(1) }
        }
        print("PASS: first click opened", target)
    }

    private static func verifyMeterChoices(_ view: MixerSettingsView, model: MixerModel) throws {
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        final class InputWindow: NSWindow {
            override var isKeyWindow: Bool { true }
            override var canBecomeKey: Bool { false }
        }
        let window = InputWindow(contentRect: CGRect(origin: CGPoint(x: -6000, y: -6000), size: size),
                                 styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        window.displayIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        func click(_ x: Int, _ y: Int) throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { throw NSError(domain: "Pointer", code: 1) }
                window.sendEvent(event)
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.025))
            }
        }
        // This preview model only toggles a Boolean. No audio source is needed.
        func toggleLevels(_ enabled: Bool) throws {
            try click(452, 95)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
            precondition(model.liveMetersEnabled == enabled && host.fittingSize == size)
        }
        try click(366, 48)
        precondition(model.appearance.meterStyle == .gradient && !model.liveMetersEnabled)
        precondition(model.appearance.menuBarIcon == .sliders)
        func iconMask(_ icon: MixGlideMark, inUse: Bool, symbol: String = "speaker.wave.2.fill") -> [UInt8] {
            let image = icon.statusImage(inUse: inUse, speakerSymbol: symbol)
            precondition(image.isTemplate && image.size == NSSize(width: 18, height: 18))
            guard let data = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data) else {
                preconditionFailure("Cannot render menu bar icon \(icon)")
            }
            var mask: [UInt8] = []
            for y in 0..<bitmap.pixelsHigh {
                for x in 0..<bitmap.pixelsWide {
                    mask.append(UInt8(bitmap.colorAt(x: x, y: y)!.alphaComponent * 255))
                }
            }
            return mask
        }
        var speakers = Set<[UInt8]>()
        for level in [-1, 0, 1, 50, 100] {
            let output = SystemOutputControlState(volume: Double(max(level, 0)) / 100, muted: level < 0)
            let symbol = SpeakerIndicator(output: output, software: nil).symbol
            let idle = iconMask(.speaker, inUse: false, symbol: symbol)
            let active = iconMask(.speaker, inUse: true, symbol: symbol)
            precondition(idle.contains { $0 > 0 } && speakers.insert(idle).inserted && idle != active)
        }
        print("PASS: five distinct fixed-size speaker icons with independent audio indicators")
        var masks = Set<[UInt8]>()
        for (i, icon) in MixGlideMark.allCases.enumerated().reversed() {
            try click(230 + 68 * i, 217)
            precondition(model.appearance.menuBarIcon == icon && host.fittingSize == size)
            let idle = iconMask(icon, inUse: false)
            let active = iconMask(icon, inUse: true)
            precondition(idle.contains { $0 > 0 } && masks.insert(idle).inserted, "Blank or duplicate icon")
            precondition(idle.count == active.count && idle != active && zip(idle, active).allSatisfy { $0 <= $1 },
                         "Audio indicator must add visible pixels without removing the icon")
        }
        try click(303, 271)
        precondition(model.appearance.themeColor == .lavender)
        try toggleLevels(true)
        for (i, style) in MixerAppearance.MeterStyle.allCases.enumerated() {
            try click(230 + 68 * i, 48)
            for (j, color) in ThemeColor.allCases.enumerated() {
                try click(227 + 38 * j, 271)
                guard model.appearance.themeColor == color, model.appearance.meterStyle == style,
                      model.liveMetersEnabled, model.appearance.layout == .capsule, host.fittingSize == size else {
                    print("FAIL: meter selection", style, color, model.appearance, size)
                    exit(1)
                }
            }
        }
        try toggleLevels(false)
        try click(230, 48)
        precondition(model.appearance.meterStyle == .glow)
        try toggleLevels(true)
        precondition(model.appearance.meterStyle == .glow)
        try click(365, 456)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
        try click(230, 48)
        precondition(model.appearance.layout == .classic && model.appearance.meterStyle == .glow)
        try click(434, 217)
        precondition(model.appearance.menuBarIcon == .speaker)
        try click(227, 271)
        precondition(model.appearance.themeColor == .system)
        try click(130, 456)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
        try click(366, 48)
        precondition(model.appearance.layout == .capsule && model.appearance.meterStyle == .waveform)
        try toggleLevels(false)
        precondition(model.appearance.menuBarIcon == .speaker)
        print("PASS: menu bar icon selection, distinct rendered templates and audio indicators")
        print("PASS: style visibility, retained selection, accent choices and stable settings size")
    }

    private static func verifyRowInput(classic: Bool, meters: Bool,
                                       style: MixerAppearance.MeterStyle = .gradient) throws {
        let model = MixerModel()
        if meters {
            model.appearance.meterStyle = style
            model.toggleLiveMeters()
            model.meterPeaks.send(["safari": 0.5])
        }
        if classic { model.appearance.layout = .classic }
        model.enabled = true
        model.showRouteIssues = false
        let root = MixerPanel(previewModel: model, width: model.appearance.layout.panelWidth, draft: nil,
                              previewSystemOutput: SystemOutputModel(backend: PreviewSystemOutputBackend(reading: nil, options: [])))
        let host = NSHostingView(rootView: root)
        let size = host.fittingSize
        final class InputWindow: NSWindow {
            override var isKeyWindow: Bool { true }
            override var canBecomeKey: Bool { false }
        }
        let window = InputWindow(contentRect: CGRect(origin: CGPoint(x: -6000, y: -6000), size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        window.displayIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
        if meters && !classic {
            for index in 0..<16 {
                model.meterBands.send(["safari": MeterLights.previewBands(Float(index % 8) / 7),
                                       "archive": MeterLights.previewBands(0.8)])
                model.meterPeaks.send(["safari": pow(10, -Float(index % 8) / 4), "archive": 0.12])
            }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
            guard host.fittingSize == size else { throw NSError(domain: "MeterLayout", code: 1) }
            print("PASS: meter layout", style)
        }
        let y = model.appearance.layout.verticalInset + model.appearance.layout.rowHeight * 1.5 // Third row from the top.
        func send(_ type: NSEvent.EventType, _ x: CGFloat, dy: CGFloat = 0, clicks: Int = 1) throws {
            guard let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y + dy), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: clicks, pressure: 1) else { throw NSError(domain: "Pointer", code: 1) }
            window.sendEvent(event)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.025))
        }
        func doubleClick(_ x: CGFloat, row: CGFloat) throws {
            for n in 1...2 {
                try send(.leftMouseDown, x, dy: row * model.appearance.layout.rowHeight, clicks: n)
                try send(.leftMouseUp, x, dy: row * model.appearance.layout.rowHeight, clicks: n)
            }
        }
        let initial = model.apps.map(\.id)
        func move(_ row: CGFloat, by distance: CGFloat) throws {
            let start = row * model.appearance.layout.rowHeight
            try send(.leftMouseDown, 90, dy: start)
            try send(.leftMouseDragged, 90, dy: start - distance * 0.3)
            try send(.leftMouseDragged, 108, dy: start - distance)
            try send(.leftMouseUp, 108, dy: start - distance)
        }
        try send(.leftMouseDown, 90)
        try send(.leftMouseDragged, 90, dy: -40)
        guard let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)
        else { throw NSError(domain: "CancelOrder", code: 1) }
        NSApp.sendEvent(escape)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
        try send(.leftMouseDragged, 145, dy: -48)
        try send(.leftMouseUp, 145, dy: -48)
        guard window.isVisible, !model.hasManualOrder, model.apps.map(\.id) == initial else {
            print("FAIL: Esc during reorder", classic, model.apps.map(\.id)); exit(1)
        }
        print("PASS: Escape aborts reorder and keeps mixer open", classic)
        try move(0, by: 48)
        guard model.apps.map(\.id) == ["quicktime", "archive", "music", "safari"] else {
            print("FAIL: ordinary reorder", classic, model.apps.map(\.id), model.edits); exit(1)
        }
        try move(1, by: -48)
        guard model.apps.map(\.id) == ["archive", "quicktime", "music", "safari"] else {
            print("FAIL: favorite reorder", classic, model.apps.map(\.id)); exit(1)
        }
        try move(0, by: -48)
        precondition(model.apps.map(\.id) == ["archive", "quicktime", "music", "safari"])
        let menu = root.previewMenu(for: nil)
        menu.update()
        let reset = menu.indexOfItem(withTitle: L10n.text("Restore Default Order"))
        guard reset >= 0 else { print("FAIL: missing restore order"); exit(1) }
        menu.performActionForItem(at: reset)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        precondition(!model.hasManualOrder && model.apps.map(\.id) == initial && model.edits.isEmpty && model.mutes.isEmpty && model.openedApps.isEmpty)
        print("PASS: ordinary and favorite drag, group boundary and reset", classic)
        precondition(model.isOfflineFavorite(model.apps[1]))
        try doubleClick(90, row: 0)
        try doubleClick(90, row: 1)
        try doubleClick(160, row: 0)
        if classic { try doubleClick(50, row: 0) }
        let expected = ["safari", "archive", "safari"] + (classic ? ["safari"] : [])
        guard model.openedApps == expected, model.edits.isEmpty, model.mutes.isEmpty else {
            print("FAIL: double-click", classic, model.openedApps, model.edits, model.mutes)
            exit(1)
        }
        defer { precondition(model.openedApps == expected, "Audio controls must not open applications") }
        print("PASS: double-click opens running and offline favorite rows without audio edits", classic)
        let nextRow = -model.appearance.layout.rowHeight
        if classic {
            try send(.leftMouseDown, 335)
            try send(.leftMouseDragged, 290)
            try send(.leftMouseUp, 290)
            print("Classic drag: \(model.edits), completed gestures: \(model.ended)")
            guard let value = model.edits.last, value < 62, value > 0, model.ended == 1 else {
                throw NSError(domain: "ClassicDrag", code: 4)
            }
            print("PASS: classic slider receives pointer drag after opening apps")
        } else {
            try send(.leftMouseDown, 270)
            try send(.leftMouseUp, 270)
            guard model.edits.isEmpty else { throw NSError(domain: "CapsuleClick", code: 3) }
            try send(.leftMouseDown, 320)
            try send(.leftMouseDragged, 300)
            try send(.leftMouseDragged, 278)
            try send(.leftMouseUp, 278)
            print("Capsule drag: \(model.edits), completed gestures: \(model.ended)")
            guard model.edits.last == 52, model.ended == 1 else { throw NSError(domain: "CapsuleDrag", code: 1) }
            for x: CGFloat in [meters ? 24 : 100, 50, 346, 390] {
                let before = model.ended
                try send(.leftMouseDown, x)
                try send(.leftMouseDragged, x - 10)
                try send(.leftMouseUp, x - 10)
                print("Drag from x=\(x), edits=\(model.edits), ended=\(model.ended), mutes=\(model.mutes)")
                guard model.ended == before + 1, model.edits.last == 60, model.mutes.isEmpty else {
                    throw NSError(domain: "WholeRowDrag", code: Int(x))
                }
            }
            let count = model.edits.count
            try send(.leftMouseDown, 50)
            try send(.leftMouseUp, 50)
            guard model.mutes == ["safari"], model.edits.count == count else { throw NSError(domain: "CapsuleMute", code: 2) }
            try send(.leftMouseDown, 320)
            try send(.leftMouseDragged, 321, dy: 12)
            try send(.leftMouseDragged, 360, dy: 18)
            try send(.leftMouseUp, 360, dy: 18)
            guard model.edits.count == count, Set(model.editedIDs) == ["safari"] else {
                throw NSError(domain: "VerticalDrag", code: 5)
            }
            try send(.leftMouseDown, 320, dy: nextRow)
            try send(.leftMouseDragged, 337, dy: nextRow)
            try send(.leftMouseDragged, 369)
            try send(.leftMouseUp, 369)
            guard model.edits.count > count, model.editedIDs.dropFirst(count).allSatisfy({ $0 == "music" }),
                  model.ended == 6 else { throw NSError(domain: "RowTarget", code: 6) }
            print("PASS: whole-row drag, icon click, vertical guard and stable target across rows")
        }
        guard let wheel = findWheel(host) else { throw NSError(domain: "MissingWheel", code: 1) }
        func scroll(_ lines: Int32, _ dy: CGFloat = 0, momentum: Bool = false, option: Bool = false) throws -> Bool {
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                   wheel1: lines, wheel2: 0, wheel3: 0) else { throw NSError(domain: "Wheel", code: 1) }
            cg.flags = option ? .maskAlternate : []
            if momentum { cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 1) }
            guard let event = NSEvent(cgEvent: cg) else { throw NSError(domain: "Wheel", code: 2) }
            let point = wheel.convert(CGPoint(x: 320, y: y + dy), from: nil)
            return wheel.consume(event, at: point)
        }
        guard wheel.input?.blocked == false else { throw NSError(domain: "EditorOpenedAfterDrag", code: 1) }
        let before = model.edits.count
        let completed = model.ended
        let up = try scroll(1)
        let down = try scroll(-1)
        _ = try scroll(1, nextRow, momentum: true)
        let gap = try scroll(1, nextRow / 2)
        let other = try scroll(-1, nextRow)
        wheel.finish()
        print("Wheel", wheel.bounds, model.editedIDs.dropFirst(before), model.edits.dropFirst(before), model.ended)
        guard up, down, !gap, other, Array(model.editedIDs.dropFirst(before)) == ["safari", "safari", "music"],
              Array(model.edits.dropFirst(before)) == [64, 60, 33], model.ended == completed + 2 else {
            throw NSError(domain: "WheelTarget", code: 3)
        }
        // After the list scrolls by one row, the same point should edit Music.
        let passThrough = try scroll(1, option: true)
        let original = wheel.input
        wheel.input = MixerVolumeWheel(model: model, rows: model.apps, layout: model.appearance.layout,
                                       offset: -nextRow, blocked: false)
        let shifted = try scroll(1)
        wheel.finish()
        wheel.input = original
        guard !passThrough, shifted, model.edits.count == before + 4, model.editedIDs.last == "music",
              model.edits.last == 37 else { throw NSError(domain: "WheelOffset", code: 1) }
        let percentX: CGFloat = classic ? 440 : 390
        try send(.leftMouseDown, percentX)
        try send(.leftMouseUp, percentX)
        guard wheel.input?.blocked == true else { throw NSError(domain: "MissingVolumeEditor", code: 1) }
        _ = try scroll(-1)
        guard model.edits.count == before + 4 else { throw NSError(domain: "WheelInEditor", code: 1) }
        print("PASS: wheel direction, grouping, momentum, gaps, row targeting and editor guard", model.appearance.layout)
        let many = MixerModel()
        many.appearance.layout = model.appearance.layout
        many.apps = (0..<10).map { AudioApp(id: "row-\($0)", name: "Row \($0)") }
        many.enabled = true
        many.showRouteIssues = false
        func fitted(_ height: CGFloat) -> CGFloat {
            var panel = MixerPanel(previewModel: many, width: many.appearance.layout.panelWidth, draft: nil,
                                   previewSystemOutput: SystemOutputModel(backend: PreviewSystemOutputBackend(reading: nil, options: [])))
            panel.screenHeight = height
            return NSHostingView(rootView: panel).fittingSize.height
        }
        let tall = fitted(900), short = fitted(550)
        guard tall == size.height + 6 * many.appearance.layout.rowHeight, short < 550, short < tall else {
            throw NSError(domain: "WheelPanelHeight", code: 4)
        }
        print("PASS: ten rows expand to", tall, "and fit a short display at", short)
    }
    #endif

    static func main() throws {
        _ = NSApplication.shared
        let args = CommandLine.arguments
        if args.count > 2, args[1] == "verify-first-click", args[2].hasPrefix("status-") {
            NSApp.setActivationPolicy(.accessory)
            NSApp.finishLaunching()
        } else {
            NSApp.setActivationPolicy(.prohibited)
        }
        #if PRODUCTION_PANEL
        // This headless host never finishes launching. Load the compiled icon
        // explicitly so the first frame can display it without a Dock session.
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
        }
        if args[1] == "verify-first-click" {
            try verifyFirstMenuClick(args[2])
            return
        }
        if args[1] == "verify-menus" {
            let model = MixerModel(previewOutputName: "DELL U2520DR", reference: true)
            model.enabled = true
            model.showOutputComparison = true
            model.showRouteIssues = false
            let updates = UpdateController()
            let panel = MixerPanel(previewModel: model, width: model.appearance.layout.panelWidth, draft: nil,
                                   previewSystemOutput: SystemOutputModel(backend: PreviewSystemOutputBackend(reading: nil, options: [])),
                                   previewUpdates: updates)
            func titles(_ app: AudioApp?) -> [String] {
                let menu = panel.previewMenu(for: app)
                menu.update()
                let result = menu.items.filter { !$0.isSeparatorItem }.map { $0.title }
                print("Menu", app?.name ?? "MixGlide", result)
                return result
            }
            precondition(titles(nil).contains(L10n.text("View Releases on GitHub")))
            updates.previewDistribution()
            let header = titles(nil)
            precondition(header.contains(L10n.text("Show microphone controls")))
            precondition(!header.contains(L10n.text("Restore Default Order")))
            let check = L10n.text("Check for Updates…")
            let offer = L10n.text("Update to %@…", "1.2.3")
            precondition(header.suffix(3) == [L10n.text("Settings…"), check, L10n.text("Quit MixGlide")])
            precondition(header.filter { $0 == check }.count == 1)
            updates.previewDistribution(canCheck: false)
            precondition(titles(nil) == header)
            let busy = panel.previewMenu(for: nil)
            busy.update()
            precondition(busy.item(withTitle: check)?.isEnabled == false)
            updates.previewDistribution(canCheck: false, checking: true)
            precondition(titles(nil) == header.map { $0 == check ? L10n.text("Checking for Updates…") : $0 })
            print("PASS: background work disables checking without claiming a manual check")
            updates.previewDistribution(version: "1.2.3")
            precondition(titles(nil) == header.map { $0 == check ? offer : $0 })
            updates.previewDistribution()
            precondition(titles(nil) == header)
            print("PASS: scheduled update replaces the check action in place")
            model.toggleLiveMeters()
            for layout in [MixerAppearance.Layout.classic, .capsule] {
                model.appearance.layout = layout
                let items = titles(nil)
                let classic = L10n.text("Switch to Classic Layout")
                let capsule = L10n.text("Switch to Capsule Layout")
                precondition(items.filter { $0 == classic || $0 == capsule } == [layout == .classic ? capsule : classic])
                precondition(!items.contains(L10n.text("Level Style")))
            }
            print("PASS: meter styles stay in settings")
            model.showMeterPermissionGuidance = true
            guard titles(nil).contains(L10n.text("Live Levels Unavailable…")) else {
                print("FAIL: missing meter help"); exit(1)
            }
            updates.previewDistribution(version: "1.2.3")
            let notices = titles(nil)
            precondition(notices.contains(offer) && notices.contains(L10n.text("Live Levels Unavailable…")))
            updates.previewDistribution()
            model.showMeterPermissionGuidance = false
            model.toggleLiveMeters()
            let pinned = titles(model.apps[0])
            let routed = titles(model.apps[1])
            guard header.contains(L10n.text("Settings…")), !header.contains(L10n.text("Find App…")),
                  !header.contains(L10n.text("Arrange Favorite Apps")),
                  pinned.first == L10n.text("Remove from Favorites"), routed.first == L10n.text("Add to Favorites"),
                  !pinned.contains(L10n.text("Restore App Defaults…")),
                  routed.dropLast().last == L10n.text("Restore App Defaults…"),
                  pinned.last == L10n.text("Ignore This App…"),
                  routed.last == L10n.text("Ignore This App…"),
                  routed.dropFirst().first == L10n.text("Open %@", model.apps[1].name),
                  routed.dropFirst(2).first == L10n.text("Follow System"),
                  routed.contains(L10n.text("Remember Volume by Device")),
                  routed.contains(L10n.text("Reset Volume")) else {
                print("FAIL: menu hierarchy"); exit(1)
            }
            model.togglePinned(model.apps[1])
            model.previewMemoryIDs.insert(model.apps[0].id)
            let withOrder = titles(nil)
            let withMemory = titles(model.apps[0])
            guard withOrder == header, !header.contains(L10n.text("Add Favorite App…")),
                  withMemory.dropLast().last == L10n.text("Restore App Defaults…") else {
                print("FAIL: stable header and memory actions"); exit(1)
            }
            model.showRouteIssues = true
            guard !header.contains(L10n.text("Retry Audio Connections")), titles(nil).contains(L10n.text("Retry Audio Connections")) else {
                print("FAIL: contextual retry action"); exit(1)
            }
            print("PASS: native header, contextual retry, pinned, routed and memory menus")
            return
        }
        if args[1] == "verify-hover-pairs" {
            for layout in ["classic", "capsule"] {
                let base = args[2] + "/reference-" + layout
                func bitmap(_ suffix: String) throws -> NSBitmapImageRep {
                    let data = try Data(contentsOf: URL(fileURLWithPath: base + suffix + ".png"))
                    guard let image = NSBitmapImageRep(data: data) else { throw NSError(domain: "PreviewPNG", code: 1) }
                    return image
                }
                let idle = try bitmap("")
                for (suffix, row) in [("-hover", 3), ("-devicehover", 1), ("-pinhover", 0)] {
                    let active = try bitmap(suffix)
                    let metrics: MixerAppearance.Layout = layout == "classic" ? .classic : .capsule
                    let height = Int(metrics.rowHeight)
                    let start = idle.pixelsHigh - 2 * (Int(metrics.verticalInset) + (4 - row) * height)
                    guard active.pixelsWide == idle.pixelsWide, active.pixelsHigh == idle.pixelsHigh,
                          active.bytesPerRow == idle.bytesPerRow, let a = idle.bitmapData, let b = active.bitmapData else {
                        throw NSError(domain: "HoverSize", code: row)
                    }
                    var changed = 0
                    for y in 0..<idle.pixelsHigh {
                        let offset = y * idle.bytesPerRow
                        if memcmp(a + offset, b + offset, idle.pixelsWide * idle.bitsPerPixel / 8) != 0 {
                            guard (start..<(start + height * 2)).contains(y) else {
                                print("Unexpected difference in \(layout)\(suffix) at y=\(y)")
                                exit(1)
                            }
                            changed += 1
                        }
                    }
                    guard changed > 0 else { throw NSError(domain: "MissingHover", code: row) }
                    print("PASS: \(layout)\(suffix) only changes row \(row + 1)")
                }
            }
            return
        }
        if args[1] == "verify-capsule" {
            do {
                let meters = args[2] == "meters"
                for style in meters ? MixerAppearance.MeterStyle.allCases : [.gradient] {
                    try verifyRowInput(classic: false, meters: meters, style: style)
                }
                try verifyRowInput(classic: true, meters: meters)
            }
            catch { print("FAIL: \(error)"); exit(1) }
            return
        }
        if args[1].hasPrefix("settings-") {
            let dark = args[1].hasSuffix("-dark")
            let options = StartupOptions(canManageLogin: { dark },
                readLogin: { dark ? .approvalRequired : .off },
                changeLogin: { _ in fatalError("Preview must not change login items") },
                registerShortcut: { _ in .conflict }, unregisterShortcut: {}, saveShortcut: { _ in })
            options.refreshLogin()
            options.restoreShortcut(enabled: dark)
            let model = MixerModel()
            if dark {
                model.appearance.layout = .classic
                model.appearance.showPercent = false
                model.toggleLiveMeters()
            }
            if let style = MixerAppearance.MeterStyle.allCases.first(where: { args[1].contains("-" + $0.rawValue + "-") }) {
                model.appearance.layout = .capsule
                model.appearance.meterStyle = style
                if !model.liveMetersEnabled { model.toggleLiveMeters() }
            }
            if args[1].contains("empty") { model.ignoredApps = [:] }
            let page: MixerSettingsView.Page = args[1].contains("general") ? .general :
                (args[1].contains("ignored") ? .apps : .appearance)
            let updates = UpdateController()
            if page == .general { updates.previewDistribution() }
            let settings = MixerSettingsView(model: model, options: options, updates: updates,
                                             showVolumeScenes: {}, copyDiagnostics: { false }, page: page)
            if args[1] == "settings-verify-meters" {
                try verifyMeterChoices(settings, model: model)
                return
            }
            if args[1].contains("privacy") {
                try render(settings.previewPrivacy.background(Color(nsColor: .windowBackgroundColor))
                    .preferredColorScheme(dark ? .dark : .light), to: args[2], appearance: dark ? .darkAqua : .aqua)
                return
            }
            try render(settings
                .preferredColorScheme(dark ? .dark : .light), to: args[2], appearance: dark ? .darkAqua : .aqua)
            return
        }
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
                throw NSError(domain: "MixGlide preview layout", code: 1, userInfo: ["heights": heights])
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
        if args[1].contains("-readme-") {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        }
        let fixedSystemOutput = args[1].hasPrefix("system-fixed")
        let comparison = args[1].hasPrefix("system-fixed-comparison")
        let displayName = comparison ? "DELL U2520DR" : (dark ? "External Display Audio — Recording Workstation" : "外接显示器音频")
        let model = MixerModel(previewOutputName: fixedSystemOutput ? displayName : nil, reference: args[1].contains("reference"), longDevice: args[1].contains("-longdevice-"))
        if args[1].contains("-readme-") {
            model.apps.removeAll { $0.id == "chat" }
        }
        if args[1].contains("-favorite-") {
            model.apps[0].active = false
        }
        if args[1].contains("-meters-") {
            model.toggleLiveMeters()
            if !args[1].contains("classic") {
                if let style = MixerAppearance.MeterStyle.allCases.first(where: { args[1].contains("-" + $0.rawValue + "-") }) {
                    model.appearance.meterStyle = style
                }
                model.meterBands.send(["safari": MeterLights.previewBands(1), "music": MeterLights.previewBands(0.65),
                                       "chat": MeterLights.previewBands(0.8), "player": MeterLights.previewBands(0.4)])
            }
            model.meterPeaks.send(["safari": 0.50, "music": 0.025, "chat": 0.15, "player": 0.003])
        }
        if args[1].hasPrefix("activity") {
            model.toggleLiveMeters()
            if args[1].hasSuffix("-dark") { model.showMeterPermissionGuidance = true }
            else {
                model.meterPeaks.send(["safari": 0.32, "music": 0.05])
                model.meterBands.send(["safari": MeterLights.previewBands(0.85), "music": MeterLights.previewBands(0.6)])
            }
        }
        #if PRODUCTION_PANEL
        if args[1].hasPrefix("review-scene-create") {
            let content = VolumeScenesView(previewModel: model, name: model.fixtureSceneName,
                                           appIDs: ["safari", "music"], expanded: args[1].contains("-expanded"))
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
        let width: CGFloat = dark || reviewing ? (args[1].contains("classic") ? 520 : 440) : 680
        #if PRODUCTION_PANEL
        let showingActivity = args[1].hasPrefix("activity-") || args[1].hasPrefix("review-activity")
        if args[1].contains("-hover-") { model.previewHoveredID = "player" }
        if args[1].contains("-pinhover-") { model.previewHoveredID = "safari" }
        if args[1].contains("-devicehover-") { model.previewHoveredID = "music" }
        if args[1].contains("classic") { model.appearance.layout = .classic }
        if args[1].contains("minimal") { model.appearance.showPercent = false }
        if reviewing { model.showRouteIssues = showingActivity }
        if args[1].hasPrefix("system-welcome") { model.showIntroduction = true }
        if args[1].hasPrefix("system-ready") || args[1].hasPrefix("system-fixed-comparison") {
            model.enabled = true
            model.showOutputComparison = args[1].hasPrefix("system-fixed-comparison")
        }
        if showingActivity {
            model.processOutputActivity = ProcessOutputActivity(apps: model.apps, observedAt: .now)
        }
        let draft = dark && !reviewing && !showingActivity ? MixerVolumeDraft(appID: "safari", openingFocus: nil, text: "37") : nil
        let builtIn = SystemOutputOption(uid: "preview-speaker", name: dark ? "Mac mini Speakers" : "Mac mini 扬声器")
        let display = SystemOutputOption(uid: "preview-display", name: displayName)
        let selected = fixedSystemOutput ? display : builtIn
        if args[1].contains("-volume-") {
            var state = SoftwareOutputState(uid: selected.uid)
            state.volume = 0.42
            state.phase = .active
            if args[1].contains("-checking-") { state.phase = .checking }
            if args[1].contains("-another-") { state.phase = .needsPlayback(.anotherApp) }
            if args[1].contains("-silent-") { state.phase = .needsPlayback(.noSignal) }
            if args[1].contains("-error-") { state.phase = .unavailable("No signal") }
            if args[1].contains("-resume-") {
                model.softwareVolumes[selected.uid] = SoftwareVolumePreference(state)
            } else if !args[1].contains("-offer-") {
                model.softwareOutput = state
            }
        }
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
        let panel = MixerPanel(previewModel: model, width: width, draft: draft,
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
        if args[1].contains("-readme-") {
            let card = panel.frame(width: width)
                .background(Color(nsColor: .windowBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
                .shadow(color: Color.black.opacity(0.22), radius: 14, y: 7)
                .frame(width: 590, height: 340)
                .background(LinearGradient(colors: dark ?
                    [Color(red: 0.07, green: 0.11, blue: 0.29), Color(red: 0.24, green: 0.36, blue: 0.64)] :
                    [Color(red: 0.77, green: 0.87, blue: 1), Color(red: 0.93, green: 0.90, blue: 1)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
                .environment(\.colorScheme, dark ? .dark : .light)
            try render(card.preferredColorScheme(dark ? .dark : .light), to: args[2], appearance: dark ? .darkAqua : .aqua)
            return
        }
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
        model.enabled = warning != nil
        model.testRowIssue = warning
        let output = model.devices[0].name
        let fixture = SystemOutputReading(device: SystemOutputDevice(objectID: 1, uid: "preview-speaker"),
                                          name: output, volume: volume, muted: false)
        let systemOutput = SystemOutputModel(backend: PreviewSystemOutputBackend(
            reading: fixture, options: [SystemOutputOption(uid: fixture.device.uid, name: output)]
        ))
        systemOutput.start()
        return MixerPanel(previewModel: model, width: model.appearance.layout.panelWidth, draft: nil, previewSystemOutput: systemOutput)
    }
    #endif

    private static func issueBoard(_ images: [NSImage]) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 5) {
                Text("MixGlide · 应用行警告").font(.system(size: 30, weight: .semibold))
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
                Text("MixGlide · 选择系统输出").font(.system(size: 30, weight: .semibold))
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
            ("新建音量场景", "scene-create-zh-light"),
            ("确认场景变化", "scene-plan-en-dark")
        ]
        return VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 5) {
                Text("MixGlide · 界面复盘").font(.system(size: 30, weight: .semibold))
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
        let activity = mode == "compose-activity"
        let title = scenes ? "音量场景" : activity ? "音频流活跃" : "Compact"
        return VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 7) {
                Text("MixGlide · \(title)")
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
        // Render layer-backed controls at the same resolution as the bitmap.
        func scaleLayers(_ layer: CALayer?) {
            guard let layer else { return }
            layer.contentsScale = 2
            layer.sublayers?.forEach(scaleLayers)
            layer.setNeedsDisplay()
        }
        scaleLayers(hosting.layer)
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

#if PRODUCTION_PANEL
private extension MeterLights {
    static func previewBands(_ scale: Float) -> [Float] {
        let outline: [Float] = [0.35, 0.72, 0.46, 0.88, 0.57, 0.40, 0.64, 0.43, 0.22, 0.49, 0.16, 0.26]
        return (0..<SpectrumLayout.bandCount).map { i in
            let a = outline[i / 5], b = outline[min(i / 5 + 1, outline.count - 1)]
            return scale * (a + (b - a) * Float(i % 5) / 5)
        }
    }
}
#endif
