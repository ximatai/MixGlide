import AppKit
import Carbon
import ServiceManagement

@main @MainActor struct StartupOptionsChecks {
    static func main() throws {
        let domain = "local.mixglide.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let alternate = PanelKey(code: kVK_ANSI_K, flags: [.option, .command, .capsLock])!
        assert(PanelKey.load(from: defaults) == .standard && PanelKey.standard.code == kVK_ANSI_M)
        assert(PanelKey.standard.label.hasPrefix("⌃⇧⌘"))
        assert(alternate.label.hasPrefix("⌥⌘") && alternate.modifiers == optionKey | cmdKey)
        assert(PanelKey(code: kVK_ANSI_A, flags: []) == nil)
        assert(PanelKey(code: kVK_ANSI_A, flags: .shift) == nil)
        assert(PanelKey(code: kVK_Escape, flags: .command) == nil)
        assert(PanelKey(code: kVK_F8, flags: [.control, .function])?.label == "⌃F8")
        defaults.set(["key": -5, "modifiers": -1], forKey: "MixGlide.PanelShortcut.v1")
        assert(PanelKey.load(from: defaults) == .standard)
        for key in [kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_Q, kVK_ANSI_W, kVK_Space] {
            assert(PanelKey(code: key, flags: [.command, .capsLock]) == nil)
            assert(PanelKey(code: key, flags: [.control, .command]) != nil)
            defaults.set(["key": key, "modifiers": cmdKey], forKey: "MixGlide.PanelShortcut.v1")
            assert(PanelKey.load(from: defaults) == .standard)
        }
        assert(PanelKey(code: kVK_ANSI_Z, flags: [.shift, .command]) == nil)
        defaults.removeObject(forKey: "MixGlide.PanelShortcut.v1")
        assert(PanelKey.microphone != .standard && PanelKey.microphone.modifiers == UInt32(controlKey | optionKey | cmdKey))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let installed = root.appendingPathComponent("Applications/MixGlide.app")
        let temporary = root.appendingPathComponent("build/local.noindex/MixGlide.app")
        let other = root.appendingPathComponent("Applications but not really/MixGlide.app")
        try FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        let link = root.appendingPathComponent("Applications/Linked.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: temporary)
        assert(StartupOptions.installedInApplications(installed, home: root))
        assert(!StartupOptions.installedInApplications(temporary, home: root))
        assert(!StartupOptions.installedInApplications(other, home: root))
        assert(!StartupOptions.installedInApplications(link, home: root))

        var savedMic = false
        var savedPanel = false
        func makeShortcuts() -> StartupOptions {
            let options = StartupOptions(canManageLogin: { false }, readLogin: { .off }, changeLogin: { _ in },
                registerShortcut: { _ in .registered }, unregisterShortcut: {}, saveShortcut: { savedPanel = $0 },
                panelKey: .microphone, registerMicrophone: { .registered }, saveMicrophone: { savedMic = $0 })
            options.restoreShortcut(enabled: savedPanel)
            if savedMic { options.setMicrophoneShortcut(true) }
            return options
        }
        var keys = makeShortcuts()
        keys.setMicrophoneShortcut(true)
        keys.setShortcut(true)
        assert(savedMic && !savedPanel && keys.shortcut == .conflict)
        keys = makeShortcuts()
        assert(keys.microphoneRegistration == .registered && !keys.shortcutRequested)
        assert(keys.changeShortcut(to: .microphone) == .conflict)
        keys.setMicrophoneShortcut(false)
        keys.setShortcut(true)
        keys.setMicrophoneShortcut(true)
        assert(!savedMic && savedPanel && keys.microphoneRegistration == .conflict)
        savedMic = true
        keys = makeShortcuts()
        assert(!savedMic && keys.shortcut == .registered && keys.microphoneRegistration == .conflict)
        print("PASS: microphone and panel hotkeys remain mutually exclusive across restarts")

        enum Failure: Error { case fixture }
        var installedHere = false
        var login: LoginItemStatus = .off
        var loginChanges: [Bool] = []
        var failLogin = false
        var ignoreLogin = false
        var hotkey: PanelShortcutRegistration = .conflict
        var attempts: [PanelKey] = []
        var unregisters = 0
        var stored: [Bool] = []
        let model = StartupOptions(canManageLogin: { installedHere }, readLogin: { login }, changeLogin: {
            loginChanges.append($0)
            if ignoreLogin { return }
            if failLogin { throw Failure.fixture }
            login = $0 ? .approvalRequired : .off
        }, registerShortcut: { key in
            attempts.append(key)
            return hotkey
        }, unregisterShortcut: { unregisters += 1 }, saveShortcut: { stored.append($0) },
           saveKey: { $0.save(to: defaults) })
        model.restoreShortcut(enabled: false)
        model.refreshLogin()
        assert(loginChanges.isEmpty && attempts.isEmpty)
        model.setShortcut(true)
        assert(model.shortcut == .conflict && model.shortcutRequested && stored == [true])
        hotkey = .registered
        model.setShortcut(true)
        model.setShortcut(true)
        assert(model.shortcut == .registered && stored == [true] && attempts == [.standard, .standard])
        hotkey = .conflict
        assert(model.changeShortcut(to: alternate) == .conflict)
        assert(model.panelKey == .standard && model.shortcut == .registered && unregisters == 0)
        assert(PanelKey.load(from: defaults) == .standard)
        hotkey = .registered
        assert(model.changeShortcut(to: alternate) == nil)
        assert(attempts.last == alternate && model.panelKey == alternate)
        assert(PanelKey.load(from: UserDefaults(suiteName: domain)!) == alternate)
        assert(model.changeShortcut(to: alternate) == nil && attempts.count == 4)
        model.stop()
        assert(unregisters == 1 && stored.last == true && loginChanges.isEmpty)
        model.setShortcut(false)
        assert(unregisters == 2 && model.shortcut == nil && !model.shortcutRequested && stored.last == false)

        assert(model.changeShortcut(to: .standard) == nil && attempts.count == 4)
        assert(PanelKey.load(from: defaults) == .standard && !model.shortcutRequested)
        print("PASS: shortcut validation, conflict rollback, persistence, disabled editing and reset")

        model.setLogin(true)
        assert(loginChanges.isEmpty, "Temporary copies cannot manage login items.")
        installedHere = true
        model.setLogin(true)
        assert(model.login == .approvalRequired && loginChanges == [true])
        model.setLogin(true)
        assert(loginChanges == [true], "Refresh the actual approval state without registering again.")
        login = .enabled
        model.refreshLogin()
        assert(model.login == .enabled)
        installedHere = false
        model.setLogin(false)
        assert(loginChanges == [true], "A moved copy cannot mutate another registration.")
        installedHere = true
        failLogin = true
        model.setLogin(false)
        assert(model.login == .enabled && model.loginChangeFailed)
        failLogin = false
        model.setLogin(false)
        assert(model.login == .off && !model.loginChangeFailed)
        loginChanges.removeAll()
        login = LoginItemStatus(.notFound)
        model.refreshLogin()
        model.setLogin(false)
        assert(model.login == .missing && !model.login.isOn && loginChanges.isEmpty)
        failLogin = true
        model.setLogin(true)
        assert(model.loginChangeFailed && loginChanges == [true])
        failLogin = false
        ignoreLogin = true
        model.setLogin(true)
        assert(model.loginChangeFailed && loginChanges == [true, true])
        ignoreLogin = false
        model.setLogin(true)
        assert(model.login == .approvalRequired && !model.loginChangeFailed && loginChanges.count == 3)
        model.setLogin(true)
        login = .unavailable
        model.setLogin(true)
        model.setLogin(false)
        assert(loginChanges.count == 3)
        login = .missing
        failLogin = true
        model.setLogin(true)
        assert(model.loginChangeFailed)
        login = .enabled
        model.refreshLogin()
        assert(!model.loginChangeFailed && model.login.isOn && loginChanges.count == 4)
        print("PASS: missing login record, explicit retry, status readback and external recovery")
        print("PASS: shortcut opt-in/conflict/cleanup, login approval, failed unregister, and temporary or moved app guard")
    }
}
