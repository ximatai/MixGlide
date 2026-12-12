import Foundation

/// Display order for the pinned block. Pin membership and audio settings live separately.
struct PinnedOrder {
    private(set) var ids: [AudioApp.ID]

    init(saved: [AudioApp.ID] = [], pins: [AudioApp.ID: PinnedApplication] = [:]) {
        var seen: Set<AudioApp.ID> = []
        ids = saved.filter { pins[$0] != nil && seen.insert($0).inserted }

        let missing = pins.filter { !seen.contains($0.key) }.sorted {
            let comparison = $0.value.name.localizedStandardCompare($1.value.name)
            return comparison == .orderedSame ? $0.key < $1.key : comparison == .orderedAscending
        }
        ids.append(contentsOf: missing.map(\.key))
    }

    func arrange(_ rows: [AudioApp]) -> [AudioApp] {
        guard !ids.isEmpty else { return rows }
        let pinnedIDs = Set(ids)
        var pinnedRows: [AudioApp.ID: AudioApp] = [:]
        let ordinary = rows.filter { row in
            guard pinnedIDs.contains(row.id) else { return true }
            pinnedRows[row.id] = row
            return false
        }
        return ids.compactMap { pinnedRows[$0] } + ordinary
    }
}

// Display lifetime is independent of route lifetime. A pause can close
// an audio process while its host app is still running.
struct PanelAppVisibility {
    private var recent: [String: (name: String, until: ContinuousClock.Instant)] = [:]
    private(set) var hasUnidentifiedWebAudio = false

    mutating func rows(_ discovered: [AudioApp], pinned: [String: PinnedApplication],
                       policy: AudioManagementPolicy, now: ContinuousClock.Instant,
                       needsAttention: (AudioApp) -> Bool, isRunning: (String) -> Bool) -> [AudioApp] {
        recent = recent.filter { now < $0.value.until && !policy.excludes($0.key) }
        let live = discovered.filter { !$0.processes.isEmpty && !policy.excludes($0.id) }
        for app in live where app.active {
            recent[app.id] = (app.name, now.advanced(by: .seconds(8)))
        }
        var rows = live.filter { pinned[$0.id] != nil || recent[$0.id] != nil || needsAttention($0) }
        let missing = Set(pinned.keys).union(recent.keys).subtracting(live.map(\.id))
        for id in missing.sorted() where !policy.excludes(id) {
            guard isRunning(id), let name = pinned[id]?.name ?? recent[id]?.name else {
                recent.removeValue(forKey: id)
                continue
            }
            rows.append(AudioApp(id: id, name: name, url: nil, processes: [], active: false, sourceDevices: []))
        }
        // Keep the audio inventory intact for held taps and ownership changes.
        // Only collapse informational helpers, never an actual route warning.
        hasUnidentifiedWebAudio = false
        return rows.filter { app in
            guard !app.hasResolvedOwner, !needsAttention(app) else { return true }
            hasUnidentifiedWebAudio = true
            return false
        }
    }
}
