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

/// A display-only override. Keep the original favorites order intact for reset.
/// An empty group follows its existing automatic order until its first move.
struct ManualAppOrder: Codable, Equatable {
    private var favorites: [String] = []
    private var ordinary: [String] = []
    var isEmpty: Bool { favorites.isEmpty && ordinary.isEmpty }

    private static func unique(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    mutating func arrange(_ rows: [AudioApp], pins: PinnedOrder, previous: [AudioApp]) -> [AudioApp] {
        let defaults = pins.arrange(rows)
        guard !isEmpty else { return defaults }
        let pinned = Set(pins.ids)
        if !favorites.isEmpty {
            favorites = Self.unique(favorites.filter(pinned.contains) + pins.ids)
        }
        ordinary.removeAll(where: pinned.contains)
        let byID = Dictionary(uniqueKeysWithValues: defaults.map { ($0.id, $0) })
        let top = favorites.isEmpty ? pins.ids : favorites
        var bottom = defaults.filter { !pinned.contains($0.id) }
        if !ordinary.isEmpty {
            // Keep new arrivals in display order without logging every app to preferences.
            let order = Self.unique(ordinary + previous.map(\.id) + bottom.map(\.id))
            var ordered = order.compactMap { byID[$0] }.filter { !pinned.contains($0.id) && $0.controllable }.makeIterator()
            for i in bottom.indices where bottom[i].controllable {
                if let app = ordered.next() { bottom[i] = app }
            }
        }
        return top.compactMap { byID[$0] } + bottom
    }

    /// Move relative to a visible neighbor, even if a scan changed the inventory.
    mutating func move(_ id: String, relativeTo anchor: String, after: Bool,
                       rows: [AudioApp], pins: PinnedOrder, snapshot: [AudioApp]) -> Bool {
        let pinned = Set(pins.ids)
        let favorite = pinned.contains(id)
        guard id != anchor, favorite == pinned.contains(anchor) else { return false }
        // The preview is frozen while scans continue. Use it for the first manual
        // order, then retain slots for previously ordered apps that are now absent.
        let visible = Set(rows.filter(\.controllable).map(\.id))
        let group = snapshot.filter { visible.contains($0.id) && pinned.contains($0.id) == favorite }.map(\.id)
        guard group.contains(id), group.contains(anchor) else { return false }
        var ids = favorite ? (favorites.isEmpty ? pins.ids : favorites) : Self.unique(ordinary + group)
        guard ids.contains(id) else { return false }
        ids.removeAll { $0 == id }
        guard let index = ids.firstIndex(of: anchor) else { return false }
        ids.insert(id, at: index + (after ? 1 : 0))
        if favorite { favorites = ids } else { ordinary = ids }
        return true
    }
}

// Display lifetime is independent of route lifetime. A pause can close
// an audio process while its host app is still running.
struct PanelAppVisibility {
    private struct Recent {
        let name: String
        let until: ContinuousClock.Instant
        let url: URL?
        let system: Bool
    }
    private var recent: [String: Recent] = [:]
    private(set) var hasUnidentifiedWebAudio = false
    // A running app with no audio stream can also have a synthetic row.
    private var favoritePlaceholders: Set<String> = []
    private(set) var offlineFavorites: Set<String> = []

    // Only the panel gets placeholders. Never infer a process or route from a saved identity.
    private mutating func appendFavorites(to rows: inout [AudioApp], pinned: [String: PinnedApplication],
                                          policy: AudioManagementPolicy, isRunning: (String) -> Bool) {
        favoritePlaceholders.removeAll(keepingCapacity: true)
        offlineFavorites.removeAll(keepingCapacity: true)
        let present = Set(rows.map(\.id))
        for (id, favorite) in pinned where !present.contains(id) && !policy.excludes(id) {
            let row = AudioApp(id: id, name: favorite.name, processes: [], active: false, sourceDevices: [])
            guard row.controllable else { continue }
            favoritePlaceholders.insert(id)
            if !isRunning(id) {
                offlineFavorites.insert(id)
                recent.removeValue(forKey: id)
            }
            rows.append(row)
        }
    }

    // Keep last known live identities during a failed scan. Also cover cold starts
    // before the first successful discovery and removal of an offline favorite.
    mutating func retainedRows(_ previous: [AudioApp], pinned: [String: PinnedApplication],
                               policy: AudioManagementPolicy, isRunning: (String) -> Bool) -> [AudioApp] {
        var rows = previous.filter { !favoritePlaceholders.contains($0.id) && !policy.excludes($0.id) }.map {
            AudioApp(id: $0.id, name: $0.name, url: $0.url, processes: [], active: false, sourceDevices: [])
        }
        appendFavorites(to: &rows, pinned: pinned, policy: policy, isRunning: isRunning)
        return rows
    }

    mutating func rows(_ discovered: [AudioApp], pinned: [String: PinnedApplication],
                       policy: AudioManagementPolicy, now: ContinuousClock.Instant,
                       showSystemProcesses: Bool = false, configured: (String) -> Bool = { _ in false },
                       isSystemComponent: (AudioApp) -> Bool = AppIdentityClassifier.isSystemComponent,
                       needsAttention: (AudioApp) -> Bool, isRunning: (String) -> Bool) -> [AudioApp] {
        recent = recent.filter { now < $0.value.until && !policy.excludes($0.key) }
        let live = discovered.filter { !$0.processes.isEmpty && !policy.excludes($0.id) }
        for app in live where app.active {
            // Service registrations are static. Avoid reading a plist on every scan.
            let system: Bool
            if app.url == nil, let previous = recent[app.id], previous.url == nil {
                system = previous.system
            } else {
                system = isSystemComponent(app)
            }
            recent[app.id] = Recent(name: app.name, until: now.advanced(by: .seconds(8)), url: app.url, system: system)
        }
        var rows = live.filter { pinned[$0.id] != nil || recent[$0.id] != nil || needsAttention($0) }
        let missing = Set(recent.keys).subtracting(pinned.keys).subtracting(live.map(\.id))
        for id in missing.sorted() where !policy.excludes(id) {
            guard isRunning(id), let name = recent[id]?.name else {
                recent.removeValue(forKey: id)
                continue
            }
            rows.append(AudioApp(id: id, name: name, url: nil, processes: [], active: false, sourceDevices: []))
        }
        appendFavorites(to: &rows, pinned: pinned, policy: policy, isRunning: isRunning)
        // Keep the audio inventory intact for held taps and ownership changes.
        // Only collapse informational helpers, never an actual route warning.
        hasUnidentifiedWebAudio = false
        return rows.filter { app in
            if !app.hasResolvedOwner {
                if needsAttention(app) { return true }
                hasUnidentifiedWebAudio = true
                return false
            }
            guard !showSystemProcesses, recent[app.id]?.system == true else { return true }
            return pinned[app.id] != nil || configured(app.id) || needsAttention(app)
        }
    }
}
