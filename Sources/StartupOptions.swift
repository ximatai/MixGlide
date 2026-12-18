import AppKit
import Carbon
import ServiceManagement
import SwiftUI

enum PanelShortcutRegistration: Equatable { case registered, conflict, unavailable }
enum LoginItemStatus: Equatable {
    case off, missing, enabled, approvalRequired, unavailable

    init(_ status: SMAppService.Status) {
        switch status {
        case .notRegistered: self = .off
        case .notFound: self = .missing
        case .enabled: self = .enabled
        case .requiresApproval: self = .approvalRequired
        @unknown default: self = .unavailable
        }
    }

    var isOn: Bool { self == .enabled || self == .approvalRequired }
}

// Carbon registers physical key positions. Store only the key code and modifiers.
@MainActor struct PanelKey: Equatable {
    let code: UInt32
    let modifiers: UInt32
    static let microphone = PanelKey(code: kVK_ANSI_M, flags: [.control, .option, .command])!
    static let standard = PanelKey(code: kVK_ANSI_M, flags: [.control, .shift, .command])!
    private static let masks: [(NSEvent.ModifierFlags, Int, String)] = [
        (.control, controlKey, "⌃"), (.option, optionKey, "⌥"), (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")
    ]
    private static let names: [Int: String] = {
        var result = [kVK_Space: "Space", kVK_LeftArrow: "←", kVK_RightArrow: "→",
                      kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Return: "↩"]
        for (i, code) in [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12,
                          kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20].enumerated() {
            result[code] = "F\(i + 1)"
        }
        return result
    }()

    // Translate the physical key through the active keyboard layout, including
    // when an input method such as Pinyin handles the original key event.
    private static func name(for code: Int) -> String? {
        if let special = names[code] { return special }
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let data = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let layout = Unmanaged<CFData>.fromOpaque(data).takeUnretainedValue()
        return withExtendedLifetime(source) {
            guard let bytes = CFDataGetBytePtr(layout) else { return nil }
            var deadKey: UInt32 = 0
            var length = 0
            var chars = [UniChar](repeating: 0, count: 8)
            let status = UCKeyTranslate(UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self),
                                        UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                        OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKey, chars.count, &length, &chars)
            guard status == noErr, length > 0 else { return nil }
            return String(decoding: chars.prefix(length), as: UTF16.self).uppercased()
        }
    }

    // Don't intercept common application commands globally, including on restore.
    static func isReserved(code: Int, flags: NSEvent.ModifierFlags) -> Bool {
        let modifiers = flags.intersection([.control, .option, .shift, .command])
        if modifiers == [.command, .shift] { return code == kVK_ANSI_Z }
        guard modifiers == .command else { return false }
        return [kVK_ANSI_A, kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_X, kVK_ANSI_Z,
                kVK_ANSI_Q, kVK_ANSI_W, kVK_ANSI_S, kVK_ANSI_H, kVK_ANSI_M,
                kVK_ANSI_F, kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_T,
                kVK_ANSI_Comma, kVK_Space].contains(code)
    }

    init?(code: Int, flags: NSEvent.ModifierFlags) {
        let flags = flags.intersection([.control, .option, .shift, .command])
        guard !flags.subtracting(.shift).isEmpty, !Self.isReserved(code: code, flags: flags),
              Self.names[code] != nil || ((0...kVK_ANSI_Grave).contains(code) && code != kVK_Tab) else { return nil }
        self.code = UInt32(code)
        modifiers = UInt32(Self.masks.reduce(0) { flags.contains($1.0) ? $0 | $1.1 : $0 })
    }

    var label: String {
        Self.masks.filter { Int(modifiers) & $0.1 != 0 }.map { $0.2 }.joined() + (Self.name(for: Int(code)) ?? "?")
    }

    private static let preference = "MixGlide.PanelShortcut.v1"
    func save(to defaults: UserDefaults) {
        defaults.set(["key": Int(code), "modifiers": Int(modifiers)], forKey: Self.preference)
    }

    static func load(from defaults: UserDefaults) -> Self {
        guard let stored = defaults.dictionary(forKey: preference) as? [String: Int],
              let key = stored["key"], let mask = stored["modifiers"] else { return .standard }
        var flags: NSEvent.ModifierFlags = []
        for (flag, bit, _) in masks where mask & bit != 0 { flags.insert(flag) }
        guard let result = Self(code: key, flags: flags), result.modifiers == mask else { return .standard }
        return result
    }
}

@MainActor final class StartupOptions: ObservableObject {
    @Published private(set) var panelKey: PanelKey
    @Published var recordingShortcut = false
    private let saveKey: (PanelKey) -> Void
    @Published private(set) var shortcut: PanelShortcutRegistration?
    @Published private(set) var shortcutRequested = false
    @Published private(set) var login: LoginItemStatus = .off
    @Published private(set) var loginChangeFailed = false
    private let readLogin: () -> LoginItemStatus
    private let changeLogin: (Bool) throws -> Void
    private let registerShortcut: (PanelKey) -> PanelShortcutRegistration
    private let unregisterShortcut: () -> Void
    private let saveShortcut: (Bool) -> Void
    private let loginPathAllowsChanges: () -> Bool
    var canManageLogin: Bool { loginPathAllowsChanges() }

    init(canManageLogin: @escaping () -> Bool, readLogin: @escaping () -> LoginItemStatus,
         changeLogin: @escaping (Bool) throws -> Void,
         registerShortcut: @escaping (PanelKey) -> PanelShortcutRegistration,
         unregisterShortcut: @escaping () -> Void, saveShortcut: @escaping (Bool) -> Void,
         panelKey: PanelKey = .standard, saveKey: @escaping (PanelKey) -> Void = { _ in },
         registerMicrophone: @escaping () -> PanelShortcutRegistration = { .unavailable },
         unregisterMicrophone: @escaping () -> Void = {},
         saveMicrophone: @escaping (Bool) -> Void = { _ in }) {
        self.registerMicrophone = registerMicrophone
        self.unregisterMicrophone = unregisterMicrophone
        self.saveMicrophone = saveMicrophone
        self.panelKey = panelKey
        self.saveKey = saveKey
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
        if enabled { shortcut = registerShortcut(panelKey) }
    }

    func setShortcut(_ enabled: Bool) {
        if enabled {
            if panelKey == .microphone && microphoneRegistration == .registered {
                shortcut = .conflict
                return
            }
            if !shortcutRequested {
                shortcutRequested = true
                saveShortcut(true)
            }
            if shortcut != .registered { shortcut = registerShortcut(panelKey) }
        } else {
            shortcutRequested = false
            unregisterShortcut()
            shortcut = nil
            saveShortcut(false)
        }
    }

    func changeShortcut(to key: PanelKey) -> PanelShortcutRegistration? {
        if key == .microphone && microphoneRegistration == .registered { return .conflict }
        if !shortcutRequested { shortcut = nil }
        if shortcutRequested && (key != panelKey || shortcut != .registered) {
            let result = registerShortcut(key)
            guard result == .registered else { return result }
            shortcut = result
        }
        panelKey = key
        saveKey(key)
        return nil
    }

    func refreshLogin() {
        let current = readLogin()
        if current.isOn != login.isOn { loginChangeFailed = false }
        login = current
    }

    func setLogin(_ enabled: Bool) {
        guard canManageLogin else { return }
        refreshLogin()
        guard login != .unavailable, login.isOn != enabled else { return }
        // A missing record can be registered on explicit opt-in. Never repair it on refresh.
        // A concurrent change can satisfy the request even if the operation throws.
        try? changeLogin(enabled)
        refreshLogin()
        loginChangeFailed = login.isOn != enabled || login == .unavailable
    }

    @Published private(set) var microphoneRegistration: PanelShortcutRegistration?
    private let registerMicrophone: () -> PanelShortcutRegistration
    private let unregisterMicrophone: () -> Void
    private let saveMicrophone: (Bool) -> Void
    private static let micPreference = "MixGlide.MicrophoneShortcutEnabled"

    func setMicrophoneShortcut(_ enabled: Bool) {
        if enabled {
            if microphoneRegistration != .registered {
                microphoneRegistration = shortcutRequested && panelKey == .microphone
                    ? .conflict : registerMicrophone()
            }
        } else {
            unregisterMicrophone()
            microphoneRegistration = nil
        }
        saveMicrophone(microphoneRegistration == .registered)
    }

    func stop() {
        unregisterShortcut()
        unregisterMicrophone()
    }

    static func live(shortcut: PanelShortcut, toggleInputMute: @escaping () -> Void) -> StartupOptions {
        let key = "MixGlide.PanelShortcutEnabled"
        let mic = PanelShortcut(signature: 0x4D584D49, action: toggleInputMute) // MXMI
        let service = SMAppService.mainApp
        let options = StartupOptions(canManageLogin: {
            installedInApplications(Bundle.main.bundleURL) &&
                Bundle.main.executableURL.map { FileManager.default.fileExists(atPath: $0.path) } == true
        }, readLogin: {
            LoginItemStatus(service.status)
        }, changeLogin: { enabled in
            if enabled { try service.register() }
            else { try service.unregister() }
        }, registerShortcut: { shortcut.register($0) }, unregisterShortcut: { shortcut.unregister() },
           saveShortcut: { UserDefaults.standard.set($0, forKey: key) },
           panelKey: PanelKey.load(from: .standard), saveKey: { $0.save(to: .standard) },
           registerMicrophone: { mic.register(.microphone) }, unregisterMicrophone: { mic.unregister() },
           saveMicrophone: { UserDefaults.standard.set($0, forKey: micPreference) })
        options.restoreShortcut(enabled: UserDefaults.standard.bool(forKey: key))
        if UserDefaults.standard.bool(forKey: micPreference) { options.setMicrophoneShortcut(true) }
        options.refreshLogin()
        return options
    }
}

@MainActor final class PanelShortcut {
    private let signature: OSType
    private let action: () -> Void
    private var handler: EventHandlerRef?
    private var registration: EventHotKeyRef?
    private var generation: UInt32 = 0

    init(signature: OSType = 0x4D58474C, action: @escaping () -> Void) {
        self.signature = signature
        self.action = action
    }

    private func installHandler() -> Bool {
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
                guard key.signature == owner.signature, key.id == owner.generation, owner.registration != nil else {
                    return OSStatus(eventNotHandledErr)
                }
                owner.action()
                return OSStatus(noErr)
            }
        }, 1, &type, context, &handler)
        return install == noErr
    }

    func register(_ key: PanelKey) -> PanelShortcutRegistration {
        guard handler != nil || installHandler() else { return .unavailable }
        let id = EventHotKeyID(signature: signature, id: generation &+ 1)
        var candidate: EventHotKeyRef?
        let status = RegisterEventHotKey(key.code, key.modifiers, id, GetApplicationEventTarget(),
                                         UInt32(kEventHotKeyExclusive), &candidate)
        guard status == noErr, let candidate else {
            if registration == nil { unregister() }
            return status == eventHotKeyExistsErr ? .conflict : .unavailable
        }
        if let registration, UnregisterEventHotKey(registration) != noErr {
            UnregisterEventHotKey(candidate)
            return .unavailable
        }
        registration = candidate
        generation = id.id
        return .registered
    }

    func unregister() {
        if let registration { UnregisterEventHotKey(registration) }
        if let handler { RemoveEventHandler(handler) }
        registration = nil
        handler = nil
    }
}
