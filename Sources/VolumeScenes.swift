import CoreAudio
import Foundation

struct VolumeSceneApp: Codable, Equatable, Identifiable {
    let id: String
    let name: String
    let volume: Double
    let muted: Bool
}

struct SceneAppList {
    let primary: [VolumeSceneApp]
    let others: [VolumeSceneApp]
    var all: [VolumeSceneApp] { primary + others }

    init(candidates: [VolumeSceneApp], primaryIDs: Set<String>) {
        primary = candidates.filter { primaryIDs.contains($0.id) }
        others = candidates.filter { !primaryIDs.contains($0.id) }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    func rows(expanded: Bool, selected: Set<String>, query: String) -> [VolumeSceneApp] {
        guard expanded else { return primary + others.filter { selected.contains($0.id) } }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return all }
        return all.filter { $0.name.localizedStandardContains(term) || $0.id.localizedStandardContains(term) }
    }
}

struct VolumeScene: Codable, Equatable, Identifiable {
    static let maxCount = 3

    let id: UUID
    let name: String
    let apps: [VolumeSceneApp]

    static func normalized(_ scenes: [Self]) -> [Self] {
        var result: [Self] = []
        var sceneIDs: Set<UUID> = []
        var names: Set<String> = []
        for scene in scenes {
            let name = scene.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let nameKey = normalizedNameKey(name)
            guard hasValidName(name), !names.contains(nameKey), !sceneIDs.contains(scene.id) else { continue }
            var appIDs: Set<String> = []
            let apps = scene.apps.filter {
                // Do not treat arbitrary strings from an invalid stored record as app IDs.
                !$0.id.isEmpty && !$0.id.contains(".unresolved.")
                    && $0.id.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0)
                        || (97...122).contains($0) || $0 == 45 || $0 == 46 }
                    && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && $0.volume.isFinite && (0...100).contains($0.volume)
                    && appIDs.insert($0.id).inserted
            }
            guard !apps.isEmpty else { continue }
            names.insert(nameKey)
            sceneIDs.insert(scene.id)
            result.append(Self(id: scene.id, name: name, apps: apps))
            if result.count == maxCount { break }
        }
        return result
    }

    static func create(name: String, appIDs: Set<String>, candidates: [VolumeSceneApp], existing: [Self]) -> Self? {
        guard existing.count < maxCount, !appIDs.isEmpty else { return nil }
        let selected = candidates.filter { appIDs.contains($0.id) }
        guard let scene = normalized([Self(id: UUID(), name: name, apps: selected)]).first,
              Set(scene.apps.map(\.id)) == appIDs,
              canUseName(scene.name, existing: existing)
        else { return nil }
        return scene
    }

    static func hasValidName(_ name: String) -> Bool {
        name.unicodeScalars.contains {
            !$0.properties.isWhitespace && $0.properties.generalCategory != .format
                && $0.properties.generalCategory != .control
        }
    }

    static func canUseName(_ name: String, existing: [Self]) -> Bool {
        hasValidName(name) && !existing.contains { normalizedNameKey($0.name) == normalizedNameKey(name) }
    }

    private static func normalizedNameKey(_ name: String) -> String {
        name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
    }
}

struct VolumeSceneChange: Equatable, Identifiable {
    let id: String
    let name: String
    let beforeVolume: Double
    let beforeMuted: Bool
    let afterVolume: Double
    let afterMuted: Bool

    var changesVolume: Bool { beforeVolume != afterVolume }
    var changesMute: Bool { beforeMuted != afterMuted }
}

struct VolumeSceneSkip: Equatable, Identifiable {
    enum Reason: Equatable { case offline, unconfirmed, wouldIncrease }

    let id: String
    let name: String
    let reason: Reason
}

struct VolumeSceneRoute: Equatable, Sendable {
    let processes: [AudioObjectID]
    let selectedOutputUID: String?
    let outputID: AudioObjectID
    let outputUID: String

    func matches(app: AudioApp, preference: Preference, output: OutputDevice) -> Bool {
        !processes.isEmpty && app.controllable && processes == app.processes.sorted()
            && selectedOutputUID == preference.outputUID && outputID == output.id && outputUID == output.uid
    }
}

struct VolumeSceneSource {
    let app: AudioApp
    let preference: Preference
    let route: VolumeSceneRoute?

    var hasKnownOnlineRoute: Bool {
        guard app.controllable, !app.processes.isEmpty, preference.customized, let route else { return false }
        return route.selectedOutputUID == preference.outputUID && route.processes == app.processes.sorted()
    }
}

struct VolumeScenePreview: Equatable {
    let sceneID: UUID
    let changes: [VolumeSceneChange]
    let skips: [VolumeSceneSkip]

    // Evidence is kept only while reviewing, never in a saved scene.
    let routes: [String: VolumeSceneRoute]
}

enum VolumeSceneApplyResult: Equatable { case applied, stale, unavailable }

func makeVolumeScenePreview(_ scene: VolumeScene, sources: [String: VolumeSceneSource]) -> VolumeScenePreview {
    var changes: [VolumeSceneChange] = []
    var skips: [VolumeSceneSkip] = []
    var routes: [String: VolumeSceneRoute] = [:]
    for saved in scene.apps {
        if let current = sources[saved.id]?.preference, current.volume == saved.volume && current.muted == saved.muted { continue }
        guard let source = sources[saved.id], !source.app.processes.isEmpty else {
            skips.append(VolumeSceneSkip(id: saved.id, name: saved.name, reason: .offline))
            continue
        }
        let name = source.app.name
        let current = source.preference
        guard source.app.active, source.hasKnownOnlineRoute, let route = source.route else {
            skips.append(VolumeSceneSkip(id: saved.id, name: name, reason: .unconfirmed))
            continue
        }
        guard saved.volume <= current.volume, !current.muted || saved.muted else {
            skips.append(VolumeSceneSkip(id: saved.id, name: name, reason: .wouldIncrease))
            continue
        }
        var updated = current
        updated.volume = saved.volume
        updated.muted = saved.muted
        guard updated.customized else {
            skips.append(VolumeSceneSkip(id: saved.id, name: name, reason: .unconfirmed))
            continue
        }
        changes.append(VolumeSceneChange(id: saved.id, name: name, beforeVolume: current.volume, beforeMuted: current.muted,
                                         afterVolume: saved.volume, afterMuted: saved.muted))
        routes[saved.id] = route
    }
    return VolumeScenePreview(sceneID: scene.id, changes: changes, skips: skips, routes: routes)
}

struct VolumeSceneUndo: Equatable {
    let changes: [VolumeSceneChange]
    let routes: [String: VolumeSceneRoute]

    init(_ preview: VolumeScenePreview) {
        changes = preview.changes
        routes = preview.routes
    }

    func restoringPreferences(
        from sources: [String: VolumeSceneSource],
        outputContext: (Preference) -> AudioUndoOutputContext
    ) -> [String: Preference]? {
        var restored: [String: Preference] = [:]
        for change in changes {
            guard let source = sources[change.id], source.hasKnownOnlineRoute,
                  let route = routes[change.id], source.route == route else { return nil }
            let current = source.preference
            var preference = current
            if change.changesVolume {
                guard current.volume == change.afterVolume else { return nil }
                preference.volume = change.beforeVolume
            }
            if change.changesMute {
                guard current.muted == change.afterMuted else { return nil }
                preference.muted = change.beforeMuted
            }
            if preference.gain > current.gain {
                // Both route identity and the existing single-change gain policy must agree.
                let output = outputContext(current)
                let original = AudioUndoDestination(selectedUID: route.selectedOutputUID, observedUID: route.outputUID)
                guard preference.customized, output.permitsGainIncrease(from: original) else { return nil }
            }
            restored[change.id] = preference
        }
        return restored.isEmpty ? nil : restored
    }
}

extension VolumeSceneSource {
    /// Preview and undo use the same route evidence. Paused undo may resolve
    /// a known output without requiring an active renderer.
    static func observed(_ app: AudioApp, preference: Preference, canVerify: Bool,
                         devices: [OutputDevice], defaultID: AudioObjectID) -> Self {
        let output: OutputDevice?
        if canVerify {
            switch decideRoute(preference, devices: devices, defaultID: defaultID) {
            case let .follow(id), let .explicit(id):
                output = devices.first { $0.id == id }
            case .wait:
                output = nil
            }
        } else {
            output = nil
        }
        let route = output.map {
            VolumeSceneRoute(processes: app.processes.sorted(), selectedOutputUID: preference.outputUID,
                             outputID: $0.id, outputUID: $0.uid)
        }
        return Self(app: app, preference: preference, route: route)
    }
}

extension VolumeScenePreview {
    func replacements(in preferences: [String: Preference]) -> [String: Preference]? {
        var updates: [String: Preference] = [:]
        for change in changes {
            guard var updated = preferences[change.id],
                  updated.volume == change.beforeVolume, updated.muted == change.beforeMuted,
                  let route = routes[change.id], updated.outputUID == route.selectedOutputUID
            else { return nil }
            updated.volume = change.afterVolume
            updated.muted = change.afterMuted
            guard updated.customized else { return nil }
            updates[change.id] = updated
        }
        return updates
    }
}
