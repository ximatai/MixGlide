import Foundation

/// Keep the v1 keys compatible with existing installs. Runtime route evidence is never persisted.
struct MixerPreferencesStore {
    private let defaults: UserDefaults
    private let ignoredKey = "MixGlide.IgnoredApplications.v1"
    var ignoredApps: [String: String] {
        get { defaults.dictionary(forKey: ignoredKey) as? [String: String] ?? [:] }
        nonmutating set { defaults.set(newValue, forKey: ignoredKey) }
    }
    private let softwareKey = "MixGlide.SoftwareVolume.v1"
    var softwareVolumes: [String: SoftwareVolumePreference] {
        get {
            let saved: [String: SoftwareVolumePreference] = read(softwareKey) ?? [:]
            return saved.filter { !$0.key.isEmpty && $0.value.valid }
        }
        nonmutating set { write(newValue, key: softwareKey) }
    }
    private let routesKey = "MixGlide.Preferences.v1"
    private let pinsKey = "MixGlide.PinnedApplications.v1"
    private let orderKey = "MixGlide.PinnedOrder.v1"
    private let manualOrderKey = "MixGlide.ManualAppOrder.v1"
    var manualOrder: ManualAppOrder {
        get { read(manualOrderKey) ?? ManualAppOrder() }
        nonmutating set {
            if newValue.isEmpty { defaults.removeObject(forKey: manualOrderKey) }
            else { write(newValue, key: manualOrderKey) }
        }
    }
    private let scenesKey = "MixGlide.VolumeScenes.v1"
    private let memoryKey = "MixGlide.DeviceVolumes.v1"
    private let guideKey = "MixGlide.IntroductionDismissed.v1"
    private let enabledKey = "MixGlide.ProcessingEnabled"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var appearance: MixerAppearance {
        get {
            let values = defaults.dictionary(forKey: "MixGlide.Appearance.v1") ?? [:]
            // Earlier betas stored the same presets as a capsule-only preference.
            let theme = values["themeColor"] as? String ?? values["meterColor"] as? String
            return MixerAppearance(
                layout: (values["layout"] as? String).flatMap(MixerAppearance.Layout.init(rawValue:)) ?? .capsule,
                palette: (values["palette"] as? String).flatMap(MixerAppearance.Palette.init(rawValue:)) ?? .system,
                showPercent: values["percent"] as? Bool ?? true,
                showSystemAudioProcesses: values["systemAudioProcesses"] as? Bool ?? false,
                meterStyle: (values["meterStyle"] as? String).flatMap(MixerAppearance.MeterStyle.init(rawValue:)) ?? .gradient,
                themeColor: theme.flatMap(ThemeColor.init(rawValue:)) ?? MixerAppearance().themeColor,
                menuBarIcon: (values["menuBarIcon"] as? String).flatMap(MixGlideMark.init(rawValue:)) ?? MixerAppearance().menuBarIcon)
        }
        nonmutating set {
            defaults.set(["layout": newValue.layout.rawValue, "palette": newValue.palette.rawValue,
                          "meterStyle": newValue.meterStyle.rawValue, "themeColor": newValue.themeColor.rawValue,
                          "menuBarIcon": newValue.menuBarIcon.rawValue, "percent": newValue.showPercent,
                          "systemAudioProcesses": newValue.showSystemAudioProcesses],
                         forKey: "MixGlide.Appearance.v1")
        }
    }

    var showIntroduction: Bool {
        !defaults.bool(forKey: guideKey) && defaults.object(forKey: enabledKey) == nil
    }
    func dismissIntroduction() { defaults.set(true, forKey: guideKey) }

    func deviceVolumes() -> DeviceVolumeMemory {
        DeviceVolumeMemory(read(memoryKey) ?? [:])
    }
    func saveDeviceVolumes(_ memory: DeviceVolumeMemory) { write(memory.entries, key: memoryKey) }

    var liveMetersEnabled: Bool {
        get { defaults.bool(forKey: "MixGlide.LiveMetersEnabled") }
        nonmutating set { defaults.set(newValue, forKey: "MixGlide.LiveMetersEnabled") }
    }

    var enabled: Bool {
        get { defaults.bool(forKey: enabledKey) }
        nonmutating set { defaults.set(newValue, forKey: enabledKey) }
    }

    private func read<T: Decodable>(_ key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func write<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    func routes() -> [String: Preference] { restoredRoutingPreferences(read(routesKey) ?? [:]) }
    func scenes() -> [VolumeScene] { VolumeScene.normalized(read(scenesKey) ?? []) }

    func loadPins() -> (pins: [String: PinnedApplication], order: PinnedOrder) {
        let stored: [String: PinnedApplication]? = read(pinsKey)
        // Corrupt pin data cannot tell us whether the order contains obsolete IDs.
        guard stored != nil || defaults.object(forKey: pinsKey) == nil else { return ([:], PinnedOrder()) }
        if let stored { savePins(stored) } // Strip legacy paths.
        let pins = stored ?? [:]
        let raw = defaults.object(forKey: orderKey)
        let ids = (raw as? [Any])?.compactMap { $0 as? String } ?? []
        let order = PinnedOrder(saved: ids, pins: pins)
        if (raw != nil || !order.ids.isEmpty), raw as? [String] != order.ids { saveOrder(order) }
        return (pins, order)
    }

    func saveRoutes(_ routes: [String: Preference]) { write(routes, key: routesKey) }
    func saveScenes(_ scenes: [VolumeScene]) { write(scenes, key: scenesKey) }
    func savePins(_ pins: [String: PinnedApplication]) { write(pins, key: pinsKey) }
    func saveOrder(_ order: PinnedOrder) { defaults.set(order.ids, forKey: orderKey) }
}

/// Coalesce edits on the main actor. A route-only edit must neither erase a
/// pending memory update nor rewrite an unchanged device-volume table.
@MainActor final class MixerPreferenceWriter {
    private let store: MixerPreferencesStore
    private var task: Task<Void, Never>?
    private var pendingRoutes: [String: Preference]?
    private var pendingMemory: DeviceVolumeMemory?

    init(store: MixerPreferencesStore) { self.store = store }

    func schedule(routes: [String: Preference], changedMemory: DeviceVolumeMemory? = nil) {
        pendingRoutes = routes
        if let changedMemory { pendingMemory = changedMemory }
        task?.cancel()
        task = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            self?.flush()
        }
    }

    func saveMemoryNow(_ memory: DeviceVolumeMemory) {
        pendingMemory = nil
        store.saveDeviceVolumes(memory)
    }

    func flush() {
        task?.cancel()
        task = nil
        let routes = pendingRoutes
        let memory = pendingMemory
        pendingRoutes = nil
        pendingMemory = nil
        if let routes { store.saveRoutes(routes) }
        if let memory { store.saveDeviceVolumes(memory) }
    }
}
