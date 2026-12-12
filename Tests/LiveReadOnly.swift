import AppKit
import SwiftUI
import CoreAudio

// Real HAL and production views, with all capture and output writes disabled.
// Do not print app names, device names, persistent IDs or user preferences.
@main @MainActor struct LiveReadOnly {
    enum Check: Error { case unsafeDefaults, unavailable, readingChanged, observation, layout }

    static func main() async {
        do { try await run() }
        catch { print("FAIL: \(error)"); exit(1) }
    }

    static func run() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let domain = "local.appmixer.readonly." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = MixerPreferencesStore(defaults: defaults)
        guard !store.enabled, store.routes().isEmpty else { throw Check.unsafeDefaults }
        let initial = HAL.defaultOutput()
        guard initial != 0 else { throw Check.unavailable }
        let model = MixerModel(store: store)
        let backend = HALSystemOutputBackend()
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
            print("PASS: live discovery, \(model.devices.count) outputs, \(eligible) eligible for app routing")
            for cycle in 1...5 {
                guard !model.enabled, !model.liveMetersEnabled, model.softwareOutput == nil,
                      model.preferences.isEmpty else { throw Check.unsafeDefaults }
                model.appearance = MixerAppearance(layout: cycle.isMultiple(of: 2) ? .classic : .capsule,
                                                   palette: cycle == 2 ? .light : .system, showPercent: cycle != 3)
                session.open(for: model)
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
                let panel = MixerPanel(model: model, systemOutput: output, showSettings: {},
                                       showVolumeScenes: {}, dismissPanel: {})
                let host = NSHostingView(rootView: panel)
                let size = host.fittingSize
                guard size.width == (cycle.isMultiple(of: 2) ? 520 : 440), size.height.isFinite, size.height > 0 else { throw Check.layout }
                host.frame = CGRect(origin: .zero, size: size)
                host.layoutSubtreeIfNeeded()
                oldHost = host
                session.close()
                guard output.state.defaultUID == nil else { throw Check.observation }
                guard HAL.defaultOutput() == initial else { throw Check.readingChanged }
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
