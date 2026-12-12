import Foundation

@main @MainActor struct StartupOptionsChecks {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let installed = root.appendingPathComponent("Applications/AppMixer.app")
        let temporary = root.appendingPathComponent("build/AppMixer.app")
        let other = root.appendingPathComponent("Applications but not really/AppMixer.app")
        try FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        let link = root.appendingPathComponent("Applications/Linked.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: temporary)
        assert(StartupOptions.installedInApplications(installed, home: root))
        assert(!StartupOptions.installedInApplications(temporary, home: root))
        assert(!StartupOptions.installedInApplications(other, home: root))
        assert(!StartupOptions.installedInApplications(link, home: root))

        enum Failure: Error { case fixture }
        var installedHere = false
        var login: LoginItemStatus = .off
        var loginChanges: [Bool] = []
        var failLogin = false
        var hotkey: PanelShortcutRegistration = .conflict
        var hotkeyAttempts = 0
        var unregisters = 0
        var stored: [Bool] = []
        let model = StartupOptions(canManageLogin: { installedHere }, readLogin: { login }, changeLogin: {
            loginChanges.append($0)
            if failLogin { throw Failure.fixture }
            login = $0 ? .approvalRequired : .off
        }, registerShortcut: {
            hotkeyAttempts += 1
            return hotkey
        }, unregisterShortcut: { unregisters += 1 }, saveShortcut: { stored.append($0) })
        model.restoreShortcut(enabled: false)
        model.refreshLogin()
        assert(loginChanges.isEmpty && hotkeyAttempts == 0)
        model.setShortcut(true)
        assert(model.shortcut == .conflict && model.shortcutRequested && stored == [true])
        hotkey = .registered
        model.setShortcut(true)
        model.setShortcut(true)
        assert(model.shortcut == .registered && stored == [true] && hotkeyAttempts == 2)
        model.stop()
        assert(unregisters == 1 && stored.last == true && loginChanges.isEmpty)
        model.setShortcut(false)
        assert(unregisters == 2 && model.shortcut == nil && !model.shortcutRequested && stored.last == false)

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
        print("PASS: shortcut opt-in/conflict/cleanup, login approval, failed unregister, and temporary or moved app guard")
    }
}
