import Carbon
import SwiftUI

@main @MainActor struct PanelRecallChecks {
    static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        Task {
            do {
                if CommandLine.arguments.count == 1 { try await cover() } else { try await test() }
            } catch {
                print(error)
                exit(1)
            }
            exit(0)
        }
        NSApp.run()
    }
    static func wait(_ ms: Int = 250) async { try? await Task.sleep(for: .milliseconds(ms)) }
    static func cover() async throws {
        let previous = NSWorkspace.shared.frontmostApplication
        let frame = NSScreen.main!.visibleFrame
        let rect = CGRect(x: frame.midX - 150, y: frame.midY - 90, width: 300, height: 180)
        let w = NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
        w.title = "MixGlide · 窗口层级测试"
        w.ignoresMouseEvents = false
        w.makeKeyAndOrderFront(nil)
        NSApp.activate()
        defer {
            w.orderOut(nil)
            previous?.activate()
        }
        await wait()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        proc.arguments = [String(w.windowNumber), String(Double(rect.midX)), String(Double(rect.midY))]
        let request = URL(fileURLWithPath: "front-\(w.windowNumber)")
        try proc.run()
        while proc.isRunning {
            if FileManager.default.fileExists(atPath: request.path) {
                let mode = try String(contentsOf: request, encoding: .utf8)
                try FileManager.default.removeItem(at: request)
                w.level = mode == "floating" ? .floating : .normal
                let width: CGFloat = mode == "strip" ? 100 : 520
                w.setFrame(
                    CGRect(x: rect.midX - width / 2, y: rect.minY, width: width, height: rect.height),
                    display: true)
                w.makeKeyAndOrderFront(nil)
                w.orderFrontRegardless()
                if mode == "settings", let child = NSRunningApplication(processIdentifier: proc.processIdentifier) {
                    NSRunningApplication.current.activate(from: child, options: [])
                }
            }
            await wait(25)
        }
        if proc.terminationStatus != 0 { throw NSError(domain: "child", code: 1) }
    }
    static func test() async throws {
        let args = CommandLine.arguments
        let coverID = Int(args[1])!
        let center = CGPoint(x: Double(args[2])!, y: Double(args[3])!)
        let domain = "local.mixglide.recall." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: "MixGlide.PanelPinned")
        defaults.set(false, forKey: "MixGlide.PanelAlwaysOnTop")
        defaults.set(
            NSStringFromPoint(CGPoint(x: center.x - 220, y: center.y + 40)), forKey: "MixGlide.PanelTopLeft")
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        defer { NSStatusBar.system.removeStatusItem(status) }
        let button = status.button!
        button.title = "…"
        await wait(400)

        let bridge = Bridge()
        bridge.statusItem = status
        bridge.defaults = defaults
        let hotkey = bridge.connect(button)
        defer {
            hotkey.unregister()
            bridge.statusPanel?.close()
        }
        let key = PanelKey(code: kVK_F19, flags: [.option, .command, .control, .shift])!
        guard hotkey.register(key) == .registered, CGPreflightPostEventAccess() else {
            print("No test key")
            exit(2)
        }
        func verify(_ condition: Bool, _ description: String) {
            if !condition {
                print("FAIL", description)
                exit(1)
            }
            print("PASS", description)
        }
        func above(_ panel: NSWindow) -> Bool {
            let list = NSWindow.windowNumbers(options: .allApplications) ?? []
            guard let i = list.firstIndex(of: NSNumber(value: panel.windowNumber)),
                let j = list.firstIndex(of: NSNumber(value: coverID))
            else { return false }
            return i < j
        }
        func obscure(_ mode: String = "normal") async throws {
            try Data(mode.utf8).write(to: URL(fileURLWithPath: "front-\(coverID)"))
            await wait(350)
        }
        func trigger(_ name: String) async {
            let count = bridge.count
            if name == "menu" {
                guard let host = button.window else { exit(1) }
                let loc = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
                func mouse(_ type: NSEvent.EventType) -> NSEvent {
                    NSEvent.mouseEvent(
                        with: type, location: loc, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                }
                NSApp.postEvent(mouse(.leftMouseUp), atStart: true)
                host.sendEvent(mouse(.leftMouseDown))
            } else {
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_F19), keyDown: down)!
                    event.flags = [.maskAlternate, .maskCommand, .maskControl, .maskShift, .maskSecondaryFn]
                    event.post(tap: .cghidEventTap)
                    await wait(65)
                }
            }
            await wait(520)
            verify(bridge.count == count + 1, name + " exactly one invocation")
        }
        func check(_ panel: MixerStatusPanel, _ name: String) {
            verify(
                panel.isVisible && above(panel) && panel.level == .normal && !panel.placement.alwaysOnTop
                    && NSWorkspace.shared.frontmostApplication?.processIdentifier == getppid(),
                name + " in front, normal level, other app remains active")
        }
        for entry in ["menu", "key"] {
            try await obscure()
            await trigger(entry)
            guard let panel = bridge.statusPanel else { exit(1) }
            check(panel, entry + " first show")
            let start = panel.frame
            for dx: CGFloat in [0, 300, -300, 110] {
                panel.setFrameOrigin(CGPoint(x: start.minX + dx, y: start.minY))
                let before = panel.frame
                try await obscure(dx == 110 ? "strip" : "normal")
                verify(!above(panel) && panel.isVisible, entry + " behind at dx=\(dx)")
                await trigger(entry)
                check(panel, entry + " recall at dx=\(dx)")
                verify(panel === bridge.statusPanel && panel.frame == before, entry + " same window and location")
            }
            await trigger(entry)
            verify(!panel.isVisible, entry + " closes when exposed")
            try await obscure("floating")
            await trigger(entry)
            guard let covered = bridge.statusPanel else { exit(1) }
            verify(covered.isVisible && !above(covered), entry + " beneath floating cover")
            await trigger(entry)
            verify(!covered.isVisible, entry + " closes beneath higher level")
            try await obscure()
        }
        defaults.set(true, forKey: "MixGlide.PanelAlwaysOnTop")
        await trigger("menu")
        let pinned = bridge.statusPanel!
        verify(pinned.level == .floating && pinned.isVisible, "pinned mode preserved")
        await trigger("key")
        verify(!pinned.isVisible, "shortcut closes pinned mode")
        defaults.set(false, forKey: "MixGlide.PanelPinned")
        await trigger("key")
        let anchored = bridge.statusPanel!
        verify(anchored.level == .statusBar && anchored.isVisible, "anchored mode preserved")
        await trigger("menu")
        verify(!anchored.isVisible, "menu closes anchored mode")

        let settings = MixerWindow(
            contentRect: CGRect(x: center.x - 120, y: center.y - 60, width: 240, height: 120),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        settings.isReleasedWhenClosed = false
        defer { settings.close() }
        for action in ["first show", "recall"] {
            // Give the covering process focus, as if the user switched to it.
            if let cover = NSRunningApplication(processIdentifier: getppid()) {
                NSApp.yieldActivation(to: cover)
            }
            try await obscure("settings")
            for _ in 0..<20 where NSWorkspace.shared.frontmostApplication?.processIdentifier != getppid() {
                await wait(50)
            }
            verify(NSWorkspace.shared.frontmostApplication?.processIdentifier == getppid(),
                   "other app active before settings " + action)
            if action == "recall" {
                verify(settings.isVisible && !above(settings), "settings can be covered")
            }
            await trigger("menu")
            bridge.statusPanel?.closeIfTransient()
            settings.presentFromMixer()
            await wait(500)
            verify(settings.isVisible && above(settings) && settings.level == .normal,
                   "settings " + action + " above another app at normal level")
        }
    }
}
@MainActor final class Bridge: NSObject {
    var statusItem: NSStatusItem?
    var statusPanel: MixerStatusPanel?

    var defaults: UserDefaults?
    var count = 0
    func connect(_ button: NSStatusBarButton) -> PanelShortcut {
        let shortcut = PanelShortcut { [weak self] in
            self?.togglePanel()
        }
        button.target = self
        button.action = #selector(togglePanel)

        return shortcut
    }
    @objc func togglePanel() {
        count += 1
        if let panel = statusPanel, panel.isVisible {
            panel.recallOrClose()
            return
        }

        let panel = MixerStatusPanel(anchor: statusItem!.button!, defaults: defaults)
        statusPanel = panel
        panel.show(Text("MixGlide").frame(width: 440, height: 80))
    }
}
