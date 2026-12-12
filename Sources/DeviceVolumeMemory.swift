import Foundation

/// Presence of an app entry is its opt-in. Never store mute, paths or device names.
struct DeviceVolumeMemory: Equatable {
    private(set) var entries: [String: [String: Double]]

    init(_ entries: [String: [String: Double]] = [:]) {
        self.entries = entries.filter { !$0.key.isEmpty }.mapValues {
            $0.filter { !$0.key.isEmpty && $0.value.isFinite && (0...100).contains($0.value) }
        }
    }

    func enabled(_ appID: String) -> Bool { entries[appID] != nil }

    mutating func setEnabled(_ enabled: Bool, appID: String) {
        guard !appID.isEmpty else { return }
        entries[appID] = enabled ? entries[appID] ?? [:] : nil
    }

    mutating func record(_ volume: Double, appID: String, uid: String?) {
        guard enabled(appID), let uid, !uid.isEmpty, volume.isFinite, (0...100).contains(volume) else { return }
        entries[appID]?[uid] = volume
    }

    func volume(_ appID: String, uid: String) -> Double? { entries[appID]?[uid] }

    func selectionVolume(_ appID: String, uid: String, current: Double) -> Double {
        min(current, volume(appID, uid: uid) ?? current)
    }
}
