import SwiftUI
import Accessibility
import AppKit
import ScreenCaptureKit

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    var model: MixerModel?
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private let panelSession = MixerPanelSession()
    private var startupOptions: StartupOptions?
    private var scenesWindow: NSWindow?
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard model != nil else { return }
        let shortcut = PanelShortcut { [weak self] in self?.togglePanel() }
        let startupOptions = StartupOptions.live(shortcut: shortcut)
        self.startupOptions = startupOptions
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = item
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: "AppMixer")
            button.target = self
            button.action = #selector(togglePanel)
        }
        // No transition interval between the panel appearing and receiving clicks.
        popover.animates = false
        popover.behavior = .transient
        popover.delegate = self
        if CommandLine.arguments.contains("--review-panel") {
            Task { await reviewPanel() }
        }
    }

    // Explicit local QA launch only. Only capture this instance's visible panel and optional settings window.
    private func reviewPanel() async {
        let folder = Bundle.main.bundleURL.deletingLastPathComponent()
        guard folder.deletingLastPathComponent().lastPathComponent == "build" else { return }
        try? await Task.sleep(for: .milliseconds(650))
        guard !popover.isShown else { return }
        togglePanel()
        guard let view = popover.contentViewController?.view, let window = view.window else { return }
        try? await Task.sleep(for: .milliseconds(850))
        guard popover.isShown, window.isVisible, view.window === window else { return }
        await captureReview(view, in: window, folder: folder, name: "Panel")
        guard CommandLine.arguments.contains("--review-settings"), popover.isShown, settingsWindow == nil else { return }
        openSettings()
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

    func applicationDidBecomeActive(_ notification: Notification) { startupOptions?.refreshLogin() }

    @objc private func togglePanel() {
        if popover.isShown { popover.performClose(nil); return }
        guard let button = statusItem?.button, let model, let startupOptions else { return }
        startupOptions.refreshLogin()
        panelSession.open(for: model)
        popover.contentViewController = NSHostingController(rootView:
            MixerPanel(model: model, systemOutput: panelSession.output, screenHeight: button.window?.screen?.visibleFrame.height,
                       showSettings: { [weak self] in self?.openSettings() },
                       showVolumeScenes: { [weak self] in self?.openVolumeScenes() },
                       dismissPanel: { [weak self] in self?.popover.performClose(nil) }))
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        guard popover.isShown else {
            panelSession.close()
            popover.contentViewController = nil
            return
        }
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        guard !popover.isShown else { return }
        panelSession.close()
        popover.contentViewController = nil
    }

    private func openSettings() {
        guard let startupOptions, let model else { return }
        popover.performClose(nil)
        startupOptions.refreshLogin()
        if settingsWindow == nil {
            let view = MixerSettingsView(model: model, options: startupOptions,
                                         showVolumeScenes: { [weak self] in self?.openVolumeScenes() },
                                         copyDiagnostics: model.copyDiagnostics)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = L10n.text("AppMixer Settings")
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.setFrameAutosaveName("AppMixer.Settings")
            settingsWindow = window
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === scenesWindow {
            model?.setScenesVisible(false)
            scenesWindow = nil
        }
        if window === settingsWindow { settingsWindow = nil }
    }

    private func openVolumeScenes() {
        guard let model else { return }
        popover.performClose(nil)
        // Preserve an in-progress draft only when bringing a visible window forward.
        if scenesWindow?.isVisible != true {
            let controller = NSHostingController(rootView: VolumeScenesView(
                model: model, closeAction: { [weak self] in self?.scenesWindow?.close() }))
            let window = NSWindow(contentViewController: controller)
            window.title = L10n.text("Volume Scenes")
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            scenesWindow = window
        }
        NSApp.activate()
        model.setScenesVisible(true)
        scenesWindow?.makeKeyAndOrderFront(nil)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        panelSession.close()
        startupOptions?.stop()
        guard let model else { return .terminateNow }
        Task { await model.shutdown(); sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}
@main @MainActor struct AppMixerApp:App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model:MixerModel
    init() {
        if CommandLine.arguments.contains("--self-test") { exit(Int32(runSelfTests())) }
        if CommandLine.arguments.contains("--inventory") { printInventory(); exit(0) }
        if CommandLine.arguments.contains("--acceptance-check") {
            let speaker = OutputDevice(id: 10, uid: "speaker", name: "Speaker")
            let duplex = OutputDevice(id: 20, uid: "headset", name: "Headset", profile: .inputStreams)
            let preference = Preference(outputUID: duplex.uid, name: "Probe")
            let report: [String: Any] = [
                "permissionDenied": audioStartFailure(kAudioHardwareIllegalOperationError).localizedDescription,
                "missingExplicitWaits": decideRoute(preference, devices: [speaker], defaultID: speaker.id) == .wait,
                "duplexRejected": decideRoute(preference, devices: [speaker, duplex], defaultID: speaker.id) == .wait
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
        let instance=MixerModel()
        _model=StateObject(wrappedValue:instance)
        delegate.model=instance
    }
    var body: some Scene {
        Settings { EmptyView() }.commandsRemoved()
    }
}
func printInventory() {
    print("AppMixer inventory (no taps or recording started)")
    print("Default output ID: \(HAL.defaultOutput())")
    do {
        for d in try HAL.devices() { print("OUTPUT id=\(d.id) uid=\(d.uid) name=\(d.name) duplexUnsupported=\(d.hasPhysicalInput) profile=\(d.profile.rawValue)") }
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
