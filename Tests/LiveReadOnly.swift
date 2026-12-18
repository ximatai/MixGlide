import AppKit
import SwiftUI
import CoreAudio

// Real HAL and production views, with all capture and output writes disabled.
// Do not print app names, device names, persistent IDs or user preferences.
@main @MainActor struct LiveReadOnly {
    enum Check: Error { case unsafeDefaults, unavailable, readingChanged, observation, layout, windowShortcuts, ownership }

    static func main() async {
        do { try await run() }
        catch { print("FAIL: \(error)"); exit(1) }
    }

    // Never show a window or post to the system event queue. Reject the
    // close after counting it so both shortcuts can use the same window.
    private static func checkWindowShortcuts() throws {
        @MainActor final class Probe: NSObject, NSWindowDelegate {
            var attempts = 0
            func windowShouldClose(_ sender: NSWindow) -> Bool {
                attempts += 1
                return false
            }
        }
        let window = MixerWindow(contentRect: NSMakeRect(0, 0, 300, 200), styleMask: [.titled, .closable],
                                 backing: .buffered, defer: true)
        let probe = Probe()
        window.delegate = probe
        func key(_ text: String, _ modifiers: NSEvent.ModifierFlags, repeated: Bool = false) throws -> NSEvent {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                               timestamp: 0, windowNumber: 0, context: nil, characters: text,
                                               charactersIgnoringModifiers: text, isARepeat: repeated,
                                               keyCode: text == "w" ? 13 : 53) else { throw Check.windowShortcuts }
            return event
        }
        guard !window.closesOnEscape else { throw Check.windowShortcuts }
        for flags: NSEvent.ModifierFlags in [[], .shift, .option, [.command, .option], [.command, .shift]] {
            _ = window.performKeyEquivalent(with: try key("w", flags))
        }
        guard probe.attempts == 0, window.performKeyEquivalent(with: try key("w", .command)),
              probe.attempts == 1, window.performKeyEquivalent(with: try key("w", .command, repeated: true)),
              probe.attempts == 1 else { throw Check.windowShortcuts }
        window.closesOnEscape = true
        window.sendEvent(try key("\u{1b}", []))
        window.sendEvent(try key("\u{1b}", [], repeated: true))
        guard probe.attempts == 2 else { throw Check.windowShortcuts }
        print("PASS: offscreen Command-W and settings Escape, no extra close on repeats or modified W")
    }

    private static func checkProcessInventory() throws {
        var cache: [AudioObjectID: CachedProcessOwner] = [:]
        var policy = AudioManagementPolicy()
        for pass in 1...2 {
            var live: Set<AudioObjectID> = []
            let devices = try HAL.devices()
            let apps = try HAL.apps(cache: &cache, liveObjects: &live)
            policy.observe(apps, devices: devices, live: live)
            let members = apps.flatMap(\.processes)
            let unresolved = apps.filter { !$0.hasResolvedOwner }
            let excluded = apps.filter { policy.excludes($0.id) }
            guard Set(members).count == members.count, live.isSuperset(of: members),
                  !apps.contains(where: { AudioManagementPolicy.isMixerApp($0.id) }),
                  !unresolved.contains(where: \.controllable),
                  policy.excludedProcesses.isSuperset(of: excluded.flatMap(\.processes))
            else { throw Check.ownership }
            print("PASS: inventory \(pass), unique objects=\(members.count), unresolved groups=\(unresolved.count), excluded groups=\(excluded.count)")
        }
    }

    static func run() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        try checkWindowShortcuts()
        let domain = "local.mixglide.readonly." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = MixerPreferencesStore(defaults: defaults)
        guard !store.enabled, store.routes().isEmpty else { throw Check.unsafeDefaults }
        let initial = HAL.defaultOutput()
        guard initial != 0 else { throw Check.unavailable }
        try checkProcessInventory()
        let model = MixerModel(store: store)
        let backend = HALSystemOutputBackend()
        let inputBackend = HALSystemOutputBackend(direction: .input)
        guard inputBackend.scope == kAudioDevicePropertyScopeInput,
              inputBackend.defaultSelector == kAudioHardwarePropertyDefaultInputDevice,
              backend.scope == kAudioDevicePropertyScopeOutput,
              backend.defaultSelector == kAudioHardwarePropertyDefaultOutputDevice else { throw Check.observation }
        let originalInput = inputBackend.read()?.device
        let output = SystemOutputModel(backend: backend)
        let session = MixerPanelSession(output: output)
        var oldHost: NSHostingView<MixerPanel>?
        do {
            for _ in 0..<100 where !model.outputInventoryKnown {
                try await Task.sleep(for: .milliseconds(50))
            }
            guard model.outputInventoryKnown, model.globalError == nil,
                  model.defaultID == initial, !model.devices.isEmpty else { throw Check.unavailable }
            let eligible = model.devices.filter { $0.profile.allowsRouting }.count
            let duplex = model.devices.filter { $0.hasPhysicalInput }.count
            print("PASS: live discovery, \(model.devices.count) outputs, \(eligible) eligible for app routing, \(duplex) with input streams")
            for cycle in 1...5 {
                guard !model.enabled, !model.liveMetersEnabled, model.softwareOutput == nil,
                      !model.holdsAudioResources, model.preferences.isEmpty else { throw Check.unsafeDefaults }
                guard model.devices.allSatisfy({ AudioManagementPolicy.supportsVolumeControl($0.uid) }),
                      !model.apps.contains(where: { AudioManagementPolicy.isProtectedApp($0.id) })
                else { throw Check.ownership }
                model.appearance = MixerAppearance(layout: cycle.isMultiple(of: 2) ? .classic : .capsule,
                                                   palette: cycle == 2 ? .light : .system, showPercent: cycle != 3)
                if cycle.isMultiple(of: 2) {
                    session.setSpeakerVisible(true)
                    guard output.state.defaultUID != nil, output.state.token == nil,
                      output.state.outputDevices.isEmpty else { throw Check.observation }
                }
                session.open(for: model)
                session.setSpeakerVisible(false)
                session.input.start()
                guard session.input.state.defaultUID == originalInput?.uid else { throw Check.observation }
                if cycle == 1 {
                    print("PASS: input metadata only, choices=\(session.input.state.outputDevices.count), volume=\(session.input.state.volume != nil), mute=\(session.input.state.muted != nil)")
                }

                // Release the previous view *after* starting observation for this session.
                withExtendedLifetime(oldHost) {}
                oldHost = nil
                for _ in 0..<20 {
                    try await Task.sleep(for: .milliseconds(100))
                    if output.state.defaultUID != nil && !output.state.outputDevices.isEmpty { break }
                }
                print("cycle \(cycle): hasDefault=\(output.state.defaultUID != nil), choices=\(output.state.outputDevices.count), HAL read=\(backend.read() != nil), HAL choices=\(backend.outputInventory()?.options.count ?? -1), epoch=\(backend.topologyEpoch)")
                guard output.state.defaultUID != nil, !output.state.outputDevices.isEmpty else {
                    throw Check.observation
                }
                let panel = MixerPanel(model: model, updates: UpdateController(), systemOutput: output, systemInput: session.input, showSettings: {},
                                       showVolumeScenes: {}, dismissPanel: {})
                let host = NSHostingView(rootView: panel)
                let size = host.fittingSize
                guard size.width == (cycle.isMultiple(of: 2) ? 520 : 440), size.height.isFinite, size.height > 0 else { throw Check.layout }
                host.frame = CGRect(origin: .zero, size: size)
                host.layoutSubtreeIfNeeded()
                oldHost = host
                session.setSpeakerVisible(true)
                session.close()
                guard output.state.defaultUID != nil, output.state.token == nil,
                      output.state.outputDevices.isEmpty else { throw Check.observation }
                session.setSpeakerVisible(false)
                guard output.state.defaultUID == nil else { throw Check.observation }
                guard HAL.defaultOutput() == initial, session.input.state.token == nil,
                      inputBackend.read()?.device == originalInput else { throw Check.readingChanged }
                print("PASS: listener and offscreen panel cycle \(cycle)")
            }
        } catch {
            session.close()
            await model.shutdown()
            throw error
        }
        await model.shutdown()
        guard HAL.defaultOutput() == initial else { throw Check.readingChanged }
        print("PASS: default output unchanged at checkpoints; no audio processing or meter capture requested")
    }
}
