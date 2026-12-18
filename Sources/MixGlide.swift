import SwiftUI
import Accessibility
import AppKit
import Combine
#if LOCAL_BETA
import ScreenCaptureKit
#endif

@MainActor private final class MicrophoneHUD {
    private(set) var window: NSPanel?
    private var timeout: Task<Void, Never>?

    func show(_ result: SystemOutputModel.MuteFeedback) {
        let (symbol, title): (String, String) = switch result {
        case .pending: ("ellipsis.circle", L10n.text("Checking microphone…"))
        case .muted: ("mic.slash.fill", L10n.text("Microphone muted"))
        case .unmuted: ("mic.fill", L10n.text("Microphone unmuted"))
        case .unsupported: ("exclamationmark.triangle", L10n.text("This input does not support device mute"))
        case .unavailable: ("exclamationmark.triangle.fill", L10n.text("Microphone unavailable"))
        case .failed: ("exclamationmark.triangle.fill", L10n.text("Microphone change not confirmed"))
        }
        let panel = window ?? NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                      backing: .buffered, defer: false)
        window = panel
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let view = NSHostingView(rootView: HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 18, weight: .medium))
                .foregroundStyle(result == .muted || result == .failed ? Color.orange : Color.primary)
            Text(title).font(.headline)
        }.padding(.horizontal, 20).padding(.vertical, 14)
          .glassEffect(.regular, in: Capsule()).padding(6).fixedSize())
        panel.contentView = view
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let size = view.fittingSize
            let area = screen.visibleFrame
            panel.setFrame(NSRect(x: area.midX - size.width / 2, y: area.minY + area.height * 0.14,
                                  width: size.width, height: size.height).integral, display: true)
        }
        panel.orderFrontRegardless()
        if result != .pending { AccessibilityNotification.Announcement(title).post() }
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(result == .pending ? 3000 : 1800)) } catch { return }
            self?.dismiss()
        }
    }

    func dismiss() {
        timeout?.cancel()
        window?.orderOut(nil)
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var model: MixerModel?
    private var statusItem: NSStatusItem?
    private var audioIndicator: AnyCancellable?
    private var statusPanel: MixerStatusPanel?
    private let panelSession = MixerPanelSession()
    private let microphoneHUD = MicrophoneHUD()
    private let updates = UpdateController()
    private var startupOptions: StartupOptions?
    private var scenesWindow: MixerWindow?
    private var settingsWindow: MixerWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let model else { return }
        let shortcut = PanelShortcut { [weak self] in
            if self?.startupOptions?.recordingShortcut == true {
                self?.startupOptions?.recordingShortcut = false
            } else {
                self?.togglePanel()
            }
        }
        let startupOptions = StartupOptions.live(shortcut: shortcut) { [weak self] in
            guard let self, self.startupOptions?.recordingShortcut != true else { return }
            self.panelSession.input.performMuteShortcut { [weak self] result in
                self?.microphoneHUD.show(result)
            }
        }
        self.startupOptions = startupOptions
        updates.start { [weak model] in model?.holdsAudioResources == true }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = item
        if let button = item.button {
            button.setAccessibilityLabel("MixGlide")
            let speaker = panelSession.output.$state.combineLatest(model.$softwareOutput)
                .map { SpeakerIndicator(output: $0, software: $1) }
                .removeDuplicates()
            let icon = model.$appearance.map(\.menuBarIcon).removeDuplicates()
                .map { [weak panelSession] mark -> AnyPublisher<(MixGlideMark, SpeakerIndicator?), Never> in
                    panelSession?.setSpeakerVisible(mark == .speaker)
                    guard mark == .speaker else { return Just((mark, nil)).eraseToAnyPublisher() }
                    return speaker.map { (mark, Optional($0)) }.eraseToAnyPublisher()
                }
                .switchToLatest()
            var lastImage: (MixGlideMark, Bool, String)?
            audioIndicator = icon.combineLatest(model.$holdsAudioResources)
                .sink { [weak button] icon, inUse in
                    let (mark, level) = icon
                    let symbol = level?.symbol ?? ""
                    let key = (mark, inUse, symbol)
                    if lastImage.map({ $0 != key }) ?? true {
                        button?.image = mark.statusImage(inUse: inUse, speakerSymbol: symbol)
                        lastImage = key
                    }
                    var details = [String]()
                    if let level { details.append(level.description) }
                    if inUse { details.append(L10n.text("System audio in use")) }
                    button?.toolTip = (["MixGlide"] + details).joined(separator: " · ")
                    button?.setAccessibilityValue(details.joined(separator: " · "))
                }
            button.target = self
            button.action = #selector(togglePanel)
        }
        #if LOCAL_BETA
        if CommandLine.arguments.contains("--review-panel") {
            Task { await reviewPanel() }
        }
        #endif
    }

    #if LOCAL_BETA
    // Explicit local QA launch only. Only capture this instance's visible panel and optional settings window.
    private func reviewPanel() async {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--review-panel"), args.indices.contains(index + 1),
              let session = UUID(uuidString: args[index + 1]),
              Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "build" else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(session.uuidString)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
        catch { return }
        defer { try? Data().write(to: folder.appendingPathComponent("ready")) }
        for _ in 0..<30 {
            try? await Task.sleep(for: .milliseconds(250))
            if statusPanel == nil { statusItem?.button?.performClick(nil) }
            if statusPanel?.isVisible == true { break }
        }
        guard let view = statusPanel?.contentViewController?.view, let window = view.window else { return }
        try? await Task.sleep(for: .milliseconds(850))
        // A window-only screenshot includes pixels beyond the physical display.
        guard statusPanel?.isVisible == true, window.isVisible, view.window === window,
              let screen = statusItem?.button?.window?.screen,
              window.frame.minX >= screen.frame.minX, window.frame.maxX <= screen.frame.maxX else { return }
        await captureReview(view, in: window, folder: folder, name: "Panel")
        if let button = statusItem?.button, let bitmap = button.bitmapImageRepForCachingDisplay(in: button.bounds) {
            button.cacheDisplay(in: button.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(
                to: folder.appendingPathComponent("MenuMark-\(UUID().uuidString).view.png"), options: .withoutOverwriting)
        }
        if args.contains("--review-microphone") {
            // Exercise the real overlay without writing to an input device.
            microphoneHUD.show(.pending)
            try? await Task.sleep(for: .milliseconds(450))
            if let hud = microphoneHUD.window, let content = hud.contentView {
                await captureReview(content, in: hud, folder: folder, name: "Microphone")
            }
            microphoneHUD.dismiss()
        }
        guard CommandLine.arguments.contains("--review-settings"), statusPanel?.isVisible == true, settingsWindow == nil else { return }
        openSettings(initialPage: args.contains("--review-general") ? .general : .appearance)
        try? await Task.sleep(for: .milliseconds(650))
        guard let settingsWindow, let content = settingsWindow.contentView else { return }
        await captureReview(content, in: settingsWindow, folder: folder, name: "Settings")
    }

    private func captureReview(_ view: NSView, in window: NSWindow, folder: URL, name: String) async {
        guard window.isVisible, view.window === window else { return }
        let destination = folder.appendingPathComponent("\(name)-\(UUID().uuidString)")
        do {
            let content = try await SCShareableContent.currentProcess
            guard let own = content.windows.first(where: {
                $0.windowID == window.windowNumber && $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier
            }) else { throw CocoaError(.fileReadUnknown) }
            let filter = SCContentFilter(desktopIndependentWindow: own)
            let config = SCStreamConfiguration()
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            config.width = Int(window.frame.width * window.backingScaleFactor)
            config.height = Int(window.frame.height * window.backingScaleFactor)
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let bitmap = NSBitmapImageRep(cgImage: image)
            try bitmap.representation(using: .png, properties: [:])?.write(to: destination.appendingPathExtension("png"), options: .withoutOverwriting)
        } catch {
            // Some macOS configurations omit menu extras from the process window list.
            guard window.isVisible, view.window === window,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(
                to: destination.appendingPathExtension("view.png"), options: .withoutOverwriting)
        }
    }

    #endif

    func applicationDidBecomeActive(_ notification: Notification) { startupOptions?.refreshLogin() }

    @objc private func togglePanel() {
        if let panel = statusPanel, panel.isVisible {
            panel.recallOrClose()
            return
        }
        guard let button = statusItem?.button, let model, let startupOptions else { return }
        startupOptions.refreshLogin()
        panelSession.open(for: model)
        let panel = MixerStatusPanel(anchor: button, defaults: .standard)
        statusPanel = panel
        panel.delegate = self
        panel.show(MixerPanel(model: model, updates: updates, systemOutput: panelSession.output, systemInput: panelSession.input,
                              screenHeight: button.window?.screen?.visibleFrame.height,
                              showSettings: { [weak self] in self?.openSettings() },
                              showVolumeScenes: { [weak self] in self?.openVolumeScenes() },
                              dismissPanel: { [weak panel] in panel?.close() }))
        if !panel.isVisible {
            statusPanel = nil
            panelSession.close()
        }
    }

    private func openSettings(initialPage: MixerSettingsView.Page = .appearance) {
        guard let startupOptions, let model else { return }
        statusPanel?.closeIfTransient()
        startupOptions.refreshLogin()
        if settingsWindow == nil {
            let view = MixerSettingsView(model: model, options: startupOptions, updates: updates,
                                         showVolumeScenes: { [weak self] in self?.openVolumeScenes() },
                                         copyDiagnostics: model.copyDiagnostics, page: initialPage)
            let window = MixerWindow(contentViewController: NSHostingController(rootView: view))
            window.closesOnEscape = true
            window.title = L10n.text("MixGlide Settings")
            window.styleMask = [.titled, .closable]
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.setFrameAutosaveName("MixGlide.Settings")
            settingsWindow = window
        }
        settingsWindow?.presentFromMixer()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === statusPanel {
            statusPanel = nil
            panelSession.close()
        }
        if window === scenesWindow {
            model?.setScenesVisible(false)
            scenesWindow = nil
        }
        if window === settingsWindow { settingsWindow = nil }
    }

    private func openVolumeScenes() {
        guard let model else { return }
        statusPanel?.closeIfTransient()
        // Preserve an in-progress draft only when bringing a visible window forward.
        if scenesWindow?.isVisible != true {
            let controller = NSHostingController(rootView: VolumeScenesView(
                model: model, closeAction: { [weak self] in self?.scenesWindow?.close() }))
            let window = MixerWindow(contentViewController: controller)
            window.title = L10n.text("Volume Scenes")
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            scenesWindow = window
        }
        model.setScenesVisible(true)
        scenesWindow?.presentFromMixer()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        statusPanel?.close()
        audioIndicator?.cancel()
        panelSession.setSpeakerVisible(false)
        panelSession.close()
        panelSession.input.stop()
        microphoneHUD.dismiss()
        startupOptions?.stop()
        guard let model else { return .terminateNow }
        Task { await model.shutdown(); sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}
@main @MainActor struct MixGlideApp:App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model:MixerModel
    init() {
        #if LOCAL_BETA
        if let action = CommandLine.arguments.dropFirst().first, ["--beta-import-preferences", "--beta-verify-preferences"].contains(action) {
            do { try BetaHandoff.run(verifyOnly: action == "--beta-verify-preferences"); exit(0) }
            catch { print("Preference handoff failed."); exit(1) }
        }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--beta-collect-review" {
            do { try BetaHandoff.collectReview(CommandLine.arguments[2]); exit(0) }
            catch { exit(1) }
        }
        if CommandLine.arguments.contains("--beta-processing") {
            print(MixerPreferencesStore().enabled ? "enabled" : "paused")
            exit(0)
        }
        if CommandLine.arguments.contains("--self-test") { exit(Int32(runSelfTests())) }
        if CommandLine.arguments.contains("--inventory") { printInventory(); exit(0) }
        if CommandLine.arguments.contains("--acceptance-check") {
            let speaker = OutputDevice(id: 10, uid: "speaker", name: "Speaker")
            let duplex = OutputDevice(id: 20, uid: "headset", name: "Headset", profile: .inputStreams)
            let candidate = OutputDevice(id: 21, uid: "candidate", name: "Stereo headset", profile: .duplexCandidate)
            let preference = Preference(outputUID: duplex.uid, name: "Probe")
            let report: [String: Any] = [
                "permissionDenied": audioStartFailure(kAudioHardwareIllegalOperationError).localizedDescription,
                "missingExplicitWaits": decideRoute(preference, devices: [speaker], defaultID: speaker.id) == .wait,
                "duplexCandidateEligible": decideRoute(Preference(name: "Probe"), devices: [speaker, candidate],
                                                        defaultID: candidate.id) == .follow(candidate.id),
                "unverifiedDuplexRejected": decideRoute(preference, devices: [speaker, duplex], defaultID: speaker.id) == .wait
                    && decideRoute(Preference(name: "Probe"), devices: [speaker, duplex], defaultID: duplex.id) == .wait
            ]
            let data = try! JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
            print(String(decoding: data, as: UTF8.self))
            exit(0)
        }
        if CommandLine.arguments.contains("--localization-check") {
            let report:[String:String]=[
                "menu":L10n.text("Follow System"),
                "voiceover":L10n.text("Volume for %@","TestApp"),
                "percentage":L10n.percent(37),
                "permission":Bundle.main.object(forInfoDictionaryKey:"NSAudioCaptureUsageDescription") as? String ?? "",
                "error":HALFailure(operation:L10n.text("Create process tap"),code:-6).localizedDescription
            ]
            let data=try! JSONSerialization.data(withJSONObject:report,options:[.sortedKeys])
            print(String(decoding:data,as:UTF8.self)); exit(0)
        }
        #endif
        let instance=MixerModel()
        _model=StateObject(wrappedValue:instance)
        delegate.model=instance
    }
    var body: some Scene {
        Settings { EmptyView() }.commandsRemoved()
    }
}
#if LOCAL_BETA
func printInventory() {
    print("MixGlide inventory (no taps or recording started)")
    print("Default output ID: \(HAL.defaultOutput())")
    do {
        for d in try HAL.devices() { print("OUTPUT id=\(d.id) uid=\(d.uid) name=\(d.name) hasPhysicalInput=\(d.hasPhysicalInput) profile=\(d.profile.rawValue)") }
        for a in try HAL.apps() { print("APP bundle=\(a.id) name=\(a.name) outputIO=\(a.active) processObjects=\(a.processes.sorted()) devices=\(a.sourceDevices.sorted())") }
    } catch { print("ERROR: \(error.localizedDescription)") }
}
func runSelfTests()->Int {
    guard AMSelfTest()==0 else { print("DSP FAIL"); return 1 }
    let devices=[OutputDevice(id:11,uid:"speakers",name:"Speaker"),OutputDevice(id:12,uid:"headphones",name:"Headphones")]
    var p=Preference(name:"Test")
    guard decideRoute(p,devices:devices,defaultID:11) == .follow(11) else { return 2 }
    p.volume=37; p.muted=true
    guard p.gain==0 && p.volume==37 else { return 3 }
    p.muted=false
    guard abs(p.gain-0.37)<0.0001 else { return 4 }
    p.outputUID="headphones"
    guard decideRoute(p,devices:devices,defaultID:11) == .explicit(12), decideRoute(p,devices:[devices[0]],defaultID:11) == .wait else { return 5 }
    p.outputUID=nil
    guard decideRoute(p,devices:devices,defaultID:12) == .follow(12) else { return 6 }
    do { let data=try JSONEncoder().encode(p); guard try JSONDecoder().decode(Preference.self,from:data)==p else { return 7 } } catch { return 8 }
    var keys = MixerVolumeKeySequence()
    guard keys.accepts(appID: "old", key: "R", isRepeat: false),
          keys.accepts(appID: "old", key: "R", isRepeat: true),
          !keys.accepts(appID: "neighbor", key: "R", isRepeat: true),
          !keys.accepts(appID: "old", key: "L", isRepeat: true),
          keys.accepts(appID: "neighbor", key: "R", isRepeat: false) else { return 9 }
    keys.reset()
    guard !keys.accepts(appID: "neighbor", key: "R", isRepeat: true) else { return 10 }
    guard confirmedOutputUnavailable(uid: "headphones", inventoryKnown: true, containsUID: false),
          !confirmedOutputUnavailable(uid: "headphones", inventoryKnown: false, containsUID: false),
          !confirmedOutputUnavailable(uid: "headphones", inventoryKnown: true, containsUID: true),
          !confirmedOutputUnavailable(uid: nil, inventoryKnown: true, containsUID: false) else { return 11 }
    print("PANEL PASS: repeat target stays tied to key-down; known-empty and unknown inventories differ")
    print("MODEL PASS: follow system, explicit UID, disconnected wait (no speaker fallback), mute restoration, Codable roundtrip")
    return 0
}
#endif
