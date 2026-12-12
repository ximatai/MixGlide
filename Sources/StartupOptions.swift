import AppKit
import Carbon
import ServiceManagement
import SwiftUI

enum PanelShortcutRegistration: Equatable { case registered, conflict, unavailable }
enum LoginItemStatus: Equatable { case off, enabled, approvalRequired, unavailable }

@MainActor final class StartupOptions: ObservableObject {
    @Published private(set) var shortcut: PanelShortcutRegistration?
    @Published private(set) var shortcutRequested = false
    @Published private(set) var login: LoginItemStatus = .off
    @Published private(set) var loginChangeFailed = false
    private let readLogin: () -> LoginItemStatus
    private let changeLogin: (Bool) throws -> Void
    private let registerShortcut: () -> PanelShortcutRegistration
    private let unregisterShortcut: () -> Void
    private let saveShortcut: (Bool) -> Void
    private let loginPathAllowsChanges: () -> Bool
    var canManageLogin: Bool { loginPathAllowsChanges() }

    init(canManageLogin: @escaping () -> Bool, readLogin: @escaping () -> LoginItemStatus,
         changeLogin: @escaping (Bool) throws -> Void,
         registerShortcut: @escaping () -> PanelShortcutRegistration,
         unregisterShortcut: @escaping () -> Void, saveShortcut: @escaping (Bool) -> Void) {
        loginPathAllowsChanges = canManageLogin
        self.readLogin = readLogin
        self.changeLogin = changeLogin
        self.registerShortcut = registerShortcut
        self.unregisterShortcut = unregisterShortcut
        self.saveShortcut = saveShortcut
    }

    static func installedInApplications(_ bundle: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        guard bundle.isFileURL else { return false }
        let installed = bundle.resolvingSymlinksInPath().standardizedFileURL
        let directories = [URL(fileURLWithPath: "/Applications", isDirectory: true),
                           home.appendingPathComponent("Applications", isDirectory: true)]
        return installed.pathExtension.lowercased() == "app" &&
            directories.contains { $0.resolvingSymlinksInPath().standardizedFileURL.path == installed.deletingLastPathComponent().path }
    }

    func restoreShortcut(enabled: Bool) {
        shortcutRequested = enabled
        if enabled { shortcut = registerShortcut() }
    }

    func setShortcut(_ enabled: Bool) {
        if enabled {
            if !shortcutRequested {
                shortcutRequested = true
                saveShortcut(true)
            }
            if shortcut != .registered { shortcut = registerShortcut() }
        } else {
            shortcutRequested = false
            unregisterShortcut()
            shortcut = nil
            saveShortcut(false)
        }
    }

    func refreshLogin() { login = readLogin() }

    func setLogin(_ enabled: Bool) {
        guard canManageLogin else { return }
        refreshLogin()
        if enabled {
            guard login == .off else { return }
        } else {
            guard login == .enabled || login == .approvalRequired else { return }
        }
        loginChangeFailed = false
        do { try changeLogin(enabled) }
        catch {
            refreshLogin()
            loginChangeFailed = enabled ? login != .enabled && login != .approvalRequired : login != .off
            return
        }
        refreshLogin()
    }

    func stop() { unregisterShortcut() }

    static func live(shortcut: PanelShortcut) -> StartupOptions {
        let key = "AppMixer.PanelShortcutEnabled"
        let service = SMAppService.mainApp
        let options = StartupOptions(canManageLogin: {
            installedInApplications(Bundle.main.bundleURL) &&
                Bundle.main.executableURL.map { FileManager.default.fileExists(atPath: $0.path) } == true
        }, readLogin: {
            switch service.status {
            case .notRegistered: .off
            case .enabled: .enabled
            case .requiresApproval: .approvalRequired
            case .notFound: .unavailable
            @unknown default: .unavailable
            }
        }, changeLogin: { enabled in
            if enabled { try service.register() }
            else { try service.unregister() }
        }, registerShortcut: { shortcut.register() }, unregisterShortcut: { shortcut.unregister() },
           saveShortcut: { UserDefaults.standard.set($0, forKey: key) })
        options.restoreShortcut(enabled: UserDefaults.standard.bool(forKey: key))
        options.refreshLogin()
        return options
    }
}

@MainActor final class PanelShortcut {
    static let label = "⌃⇧⌘M"
    private static let modifiers = UInt32(controlKey | shiftKey | cmdKey)
    private static let signature: OSType = 0x41504D58 // APMX
    private let action: () -> Void
    private var handler: EventHandlerRef?
    private var registration: EventHotKeyRef?
    private var generation: UInt32 = 0

    init(action: @escaping () -> Void) { self.action = action }

    func register() -> PanelShortcutRegistration {
        guard registration == nil else { return .registered }
        let target = GetApplicationEventTarget()
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        let context = Unmanaged.passUnretained(self).toOpaque()
        let install = InstallEventHandler(target, { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard status == noErr else { return OSStatus(eventNotHandledErr) }
            return MainActor.assumeIsolated {
                let owner = Unmanaged<PanelShortcut>.fromOpaque(context).takeUnretainedValue()
                guard key.signature == PanelShortcut.signature, key.id == owner.generation, owner.registration != nil else {
                    return OSStatus(eventNotHandledErr)
                }
                owner.action()
                return OSStatus(noErr)
            }
        }, 1, &type, context, &handler)
        guard install == noErr else { return .unavailable }

        generation &+= 1
        let id = EventHotKeyID(signature: Self.signature, id: generation)
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_M), Self.modifiers,
                                         id, target, UInt32(kEventHotKeyExclusive), &registration)
        if status == noErr, registration != nil { return .registered }
        unregister()
        return status == eventHotKeyExistsErr ? .conflict : .unavailable
    }

    func unregister() {
        if let registration { UnregisterEventHotKey(registration) }
        if let handler { RemoveEventHandler(handler) }
        registration = nil
        handler = nil
    }
}
