import AppKit
import CoreAudio
import SwiftUI
import Synchronization

// Use the same four active identities throughout. Read real output metadata,
// but never capture samples, change outputs or read the user's preferences.
private final class ProfileBackend: AudioRouteBackend {
    let scans = Mutex(0)
    func devices() throws -> [OutputDevice] { try HAL.devices() }
    func defaultOutput() -> AudioObjectID { HAL.defaultOutput() }
    func fingerprint(_ output: OutputDevice) -> [UInt64] { fatalError("Unexpected route") }
    func openApplicationTap(processes: [AudioObjectID]) -> any ApplicationAudioSession {
        fatalError("Unexpected tap")
    }
    func apps(cache: inout [AudioObjectID: CachedProcessOwner], liveObjects: inout Set<AudioObjectID>) -> [AudioApp] {
        scans.withLock { $0 += 1 }
        liveObjects = [1, 2, 3, 4]
        let output = defaultOutput()
        return liveObjects.sorted().map {
            AudioApp(id: "fixture.\($0)", name: "Player \($0)", processes: [$0], active: true, sourceDevices: [output])
        }
    }
}

@main @MainActor private struct PanelPerformance {
    static func usage() -> rusage_info_v2 {
        var info = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V2, $0)
            }
        }
        precondition(result == 0)
        return info
    }

    static func main() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let domain = "local.mixglide.profile." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = MixerPreferencesStore(defaults: defaults)
        precondition(store.routes().isEmpty)
        store.enabled = true
        let backend = ProfileBackend()
        let model = MixerModel(store: store, backend: backend)
        let session = MixerPanelSession()
        var changes = 0
        let observer = model.objectWillChange.sink { changes += 1 }
        defer { observer.cancel() }
        func measure(_ phase: String) async throws {
            try await Task.sleep(for: .seconds(2))
            precondition(model.apps.count == 4 && model.globalError == nil && !model.liveMetersEnabled)
            let count = backend.scans.withLock { $0 }
            let notifications = changes
            let first = usage()
            let start = ProcessInfo.processInfo.systemUptime
            try await Task.sleep(for: .seconds(16))
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            let last = usage()
            // proc_pid_rusage uses Mach ticks (24 MHz on some Apple Silicon).
            var scale = mach_timebase_info_data_t()
            precondition(mach_timebase_info(&scale) == KERN_SUCCESS)
            let ticks = last.ri_user_time + last.ri_system_time - first.ri_user_time - first.ri_system_time
            let nanos = Double(ticks) * Double(scale.numer) / Double(scale.denom)
            let scans = backend.scans.withLock { $0 } - count
            print(phase, "seconds", elapsed, "scans", scans, "modelChanges", changes - notifications,
                  "CPU%", nanos / 1e7 / elapsed, "interruptWakeups", last.ri_interrupt_wkups - first.ri_interrupt_wkups,
                  "footprintKiB", first.ri_phys_footprint / 1024, last.ri_phys_footprint / 1024)
        }
        try await measure("closed")
        func openHost() -> NSHostingView<MixerPanel> {
            session.open(for: model)
            let panel = MixerPanel(model: model, updates: UpdateController(), systemOutput: session.output, systemInput: session.input, showSettings: {},
                                   showVolumeScenes: {}, dismissPanel: {})
            let host = NSHostingView(rootView: panel)
            host.frame = CGRect(origin: .zero, size: host.fittingSize)
            host.layoutSubtreeIfNeeded()
            return host
        }
        do {
            let host = openHost()
            try await measure("open-offscreen")
            withExtendedLifetime(host) {}
            session.close()
        }

        // Count actual surviving views independently of allocator/cache growth.
        let hosts = NSHashTable<NSView>.weakObjects()
        for cycle in 1...100 {
            model.appearance.layout = cycle.isMultiple(of: 2) ? .classic : .capsule
            autoreleasepool {
                let host = openHost()
                hosts.add(host)
                session.close()
            }
            try await Task.sleep(for: .milliseconds(30))
            if cycle.isMultiple(of: 25) {
                try await Task.sleep(for: .milliseconds(500))
                print("panel cycles", cycle, "live hosts", hosts.allObjects.count,
                      "footprintKiB", usage().ri_phys_footprint / 1024)
            }
        }
        precondition(hosts.allObjects.isEmpty, "Offscreen panel hosts survived teardown")
        await model.shutdown()
    }
}
