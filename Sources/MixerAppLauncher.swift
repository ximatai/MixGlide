import AppKit

/// Resolve only on an explicit open request. A silent app can be running
/// without any HAL processes, and a favorite can move between launches.
enum MixerAppLauncher {
    static func target(for app: AudioApp, pinned: Bool, running: [URL],
                       installed: (String) -> URL?) -> URL? {
        guard app.controllable, !AudioManagementPolicy.isMixerApp(app.id) else { return nil }
        if let url = running.first(where: { $0 == app.url }) { return url }
        if let url = running.first { return url }
        // Don't relaunch a recently exited app from a stale audio inventory.
        return pinned ? installed(app.id) : nil
    }

    @MainActor static func open(_ app: AudioApp, pinned: Bool) async -> Bool {
        let instances = NSRunningApplication.runningApplications(withBundleIdentifier: app.id)
            .filter { !$0.isTerminated }
        let running = instances.compactMap { instance -> URL? in
            guard let url = instance.bundleURL, instance.activationPolicy != .prohibited,
                  !AppIdentityClassifier.isSystemHelper(url, policy: instance.activationPolicy) else { return nil }
            return url
        }
        let workspace = NSWorkspace.shared
        guard instances.isEmpty || !running.isEmpty,
              let url = target(for: app, pinned: pinned, running: running,
                               installed: { workspace.urlForApplication(withBundleIdentifier: $0) }),
              url.isFileURL, url.pathExtension.lowercased() == "app"
        else { return false }

        // Launch Services resolves the bundle ID even when the sandbox
        // prevents reading the application's Info.plist directly.
        // Reopen like the Dock so the app can restore its own windows.
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.createsNewApplicationInstance = false
        config.promptsUserIfNeeded = false
        do {
            _ = try await workspace.openApplication(at: url, configuration: config)
            return true
        } catch {
            return false
        }
    }
}
