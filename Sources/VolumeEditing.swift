import Foundation
import CoreAudio

struct AudioUndoDestination: Equatable {
    let selectedUID: String?
    let observedUID: String?

    init(selectedUID: String?, observedUID: String?) {
        self.selectedUID = selectedUID
        self.observedUID = observedUID
    }

    init(preference: Preference, inventoryIsCurrent: Bool, devices: [OutputDevice], defaultID: AudioObjectID) {
        selectedUID = preference.outputUID
        guard inventoryIsCurrent else {
            observedUID = nil
            return
        }
        if selectedUID == nil {
            // Compare the device macOS actually selected, even if this build cannot route to it.
            observedUID = devices.first { $0.id == defaultID }?.uid
        } else if case let .explicit(id) = decideRoute(preference, devices: devices, defaultID: defaultID) {
            observedUID = devices.first { $0.id == id }?.uid
        } else {
            observedUID = nil
        }
    }
}

struct AudioUndoOutputContext {
    let destination: AudioUndoDestination
    let inventoryIsCurrent: Bool
    let processingEnabled: Bool
    let sourceOnline: Bool

    init(preference: Preference, inventoryIsKnown: Bool, inventoryIsCurrent: Bool, devices: [OutputDevice],
         defaultID: AudioObjectID, processingEnabled: Bool, sourceOnline: Bool) {
        destination = AudioUndoDestination(preference: preference, inventoryIsCurrent: inventoryIsKnown,
                                           devices: devices, defaultID: defaultID)
        self.inventoryIsCurrent = inventoryIsCurrent
        self.processingEnabled = processingEnabled
        self.sourceOnline = sourceOnline
    }

    func permitsGainIncrease(from original: AudioUndoDestination) -> Bool {
        guard destination.selectedUID == original.selectedUID else { return false }
        if let selectedUID = destination.selectedUID {
            return inventoryIsCurrent && destination.observedUID == selectedUID
        }
        // The system default can change after the UI checks it but before the audio owner applies an edit.
        guard !processingEnabled else { return false }
        if let oldUID = original.observedUID, let newUID = destination.observedUID, oldUID != newUID {
            return false
        }
        if !sourceOnline { return true }
        return inventoryIsCurrent && original.observedUID != nil && destination.observedUID != nil
    }
}

struct AudioUndoEntry: Equatable {
    enum Change: Equatable {
        case volume(before: Double, after: Double)
        case mute(before: Bool, after: Bool)
    }

    let appID: AudioApp.ID
    let appName: String
    let change: Change
    let destination: AudioUndoDestination

    func restoredPreference(_ current: Preference, output: AudioUndoOutputContext) -> Preference? {
        var restored = current
        switch change {
        case let .volume(before, after):
            guard current.volume == after else { return nil }
            restored.volume = before
        case let .mute(before, after):
            guard current.muted == after else { return nil }
            restored.muted = before
        }
        guard restored.gain <= current.gain
            || output.permitsGainIncrease(from: destination) else { return nil }
        return restored
    }
}

struct AudioChangeHistory: Equatable {
    enum Step: Equatable {
        case single(AudioUndoEntry)
        case scene(VolumeSceneUndo)
    }

    private struct VolumeGesture: Equatable {
        let id: UUID
        let appID: AudioApp.ID
        let startVolume: Double
        let previousStep: Step?
        let destination: AudioUndoDestination
    }

    private(set) var step: Step?
    var entry: AudioUndoEntry? {
        if case let .single(entry) = step { return entry }
        return nil
    }
    private var gesture: VolumeGesture?

    mutating func beginVolumeGesture(
        for app: AudioApp, volume: Double, destination: AudioUndoDestination
    ) -> UUID {
        let id = UUID()
        gesture = VolumeGesture(id: id, appID: app.id, startVolume: volume,
                                previousStep: step, destination: destination)
        return id
    }

    mutating func endVolumeGesture(_ id: UUID) {
        if gesture?.id == id { gesture = nil }
    }

    /// Returns false for a no-op or a late update from a closed or unrelated gesture.
    mutating func recordVolume(
        for app: AudioApp, before: Double, after: Double, destination: AudioUndoDestination, gesture id: UUID?
    ) -> Bool {
        guard before != after else { return false }
        if let id {
            guard let gesture, gesture.id == id, gesture.appID == app.id else { return false }
            if after == gesture.startVolume {
                step = gesture.previousStep
            } else {
                step = .single(AudioUndoEntry(appID: app.id, appName: app.name,
                                         change: .volume(before: gesture.startVolume, after: after),
                                         destination: gesture.destination))
            }
        } else {
            gesture = nil
            step = .single(AudioUndoEntry(appID: app.id, appName: app.name, change: .volume(before: before, after: after),
                                                 destination: destination))
        }
        return true
    }

    mutating func recordMute(for app: AudioApp, before: Bool, destination: AudioUndoDestination) {
        gesture = nil
        step = .single(AudioUndoEntry(appID: app.id, appName: app.name, change: .mute(before: before, after: !before),
                                      destination: destination))
    }

    mutating func invalidateEdit(for appID: AudioApp.ID, before: Preference, after: Preference) {
        let volumeChanged = before.volume != after.volume
        let muteChanged = before.muted != after.muted
        if volumeChanged || muteChanged || (gesture?.appID == appID && before.outputUID != after.outputUID) {
            gesture = nil
        }
        guard let entry, entry.appID == appID else { return }
        switch entry.change {
        case .volume where volumeChanged, .mute where muteChanged:
            step = nil
        default:
            break
        }
    }

    mutating func recordScene(_ scene: VolumeSceneUndo) {
        guard !scene.changes.isEmpty else { return }
        gesture = nil
        step = .scene(scene)
    }

    mutating func clear() {
        gesture = nil
        step = nil
    }
}
