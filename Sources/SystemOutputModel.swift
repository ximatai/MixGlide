import Foundation
import Combine

enum OutputVolumeControl: CaseIterable, Sendable {
    case main, virtualMain

    static func read(using readValue: (Self) -> Float?) -> (control: Self, value: Double)? {
        for control in allCases {
            if let value = readValue(control), value.isFinite, (0...1).contains(value) {
                return (control, Double(value))
            }
        }
        return nil
    }
}

struct SystemOutputDevice: Equatable, Sendable {
    let objectID: UInt32
    let uid: String
}

struct SystemOutputReading: Equatable, Sendable {
    let device: SystemOutputDevice
    let name: String
    var volume: Double?
    var muted: Bool?
    var volumeControl: OutputVolumeControl = .main
    var muteReadFailed = false

    var activeControl: OutputVolumeControl? { volume == nil ? nil : volumeControl }
}

struct SystemOutputOption: Identifiable, Equatable, Sendable {
    let uid: String
    let name: String
    var id: String { uid }
}

struct SystemOutputInventory {
    let options: [SystemOutputOption]
    let canSetDefault: Bool
}

struct SystemOutputToken: Equatable, Hashable {
    let identity: UUID
}

enum SystemOutputIssue: Equatable {
    case selectionFailed, volumeWriteFailed, volumeUnconfirmed, muteWriteFailed
}

struct SystemOutputControlState: Equatable {
    var deviceName: String?
    var defaultUID: String?
    var outputDevices: [SystemOutputOption] = []
    var selectionToken: SystemOutputToken?
    var canSelectOutput: Bool { selectionToken != nil }
    var switchPending = false
    var volume: Double?
    var muted: Bool?
    var muteUnsupported = false
    var token: SystemOutputToken?
    var issue: SystemOutputIssue?
    var writeFailed: Bool { issue != nil }
}

enum SystemOutputChange: Equatable {
    case volume(Double)
    case mute(Bool)
}

/// A saved level is a suggestion for the next explicit activation, never
/// permission to start a tap when an output appears.
struct SoftwareVolumePreference: Codable, Equatable, Sendable {
    let volume: Double
    let muted: Bool
    var resume: Bool

    init?(_ state: SoftwareOutputState) {
        guard state.phase == .active else { return nil }
        volume = state.volume
        muted = state.muted
        resume = true
    }

    var valid: Bool { volume.isFinite && (0...1).contains(volume) }
}

struct SoftwareOutputState: Equatable, Sendable {
    enum PlaybackRequirement: Equatable, Sendable {
        case anotherApp, noSignal
    }

    enum Phase: Equatable, Sendable {
        case checking, active, needsPlayback(PlaybackRequirement), unavailable(String), releaseUnconfirmed(String)
    }

    let uid: String
    let token = SystemOutputToken(identity: UUID())
    var phase: Phase = .checking
    private(set) var interruptedAttenuation = false

    mutating func markUnavailable(_ message: String) {
        interruptedAttenuation = returningToOriginalVolumeMayBeLouder
        phase = .unavailable(message)
    }
    var volume = 1.0
    var muted = false
    init(uid: String, preference: SoftwareVolumePreference? = nil) {
        self.uid = uid
        if let preference, preference.valid {
            volume = preference.volume
            muted = preference.muted
        }
    }

    var gain: Float { muted ? 0 : Float(volume) }

    var returningToOriginalVolumeMayBeLouder: Bool {
        guard gain < 1 else { return false }
        switch phase {
        case .active, .releaseUnconfirmed: return true
        case .checking, .needsPlayback, .unavailable: return false
        }
    }

    var needsMonitoring: Bool {
        switch phase {
        case .checking, .active, .releaseUnconfirmed: return true
        case .needsPlayback, .unavailable: return false
        }
    }

    func gain(forApplicationGain gain: Float, outputUID: String?) -> Float {
        phase == .active && uid == outputUID ? gain * self.gain : gain
    }

    mutating func apply(_ change: SystemOutputChange, token: SystemOutputToken) -> Bool {
        guard self.token == token, phase == .active else { return false }
        switch change {
        case .volume(let value):
            guard value.isFinite, (0...1).contains(value), value != volume else { return false }
            volume = value
        case .mute(let value):
            guard value != muted else { return false }
            muted = value
        }
        return true
    }
}

enum SoftwareOutputExit {
    case manual, interrupted, deviceChanged, shutdown

    func finish(fenceApplications: () -> Void, release: () -> Bool,
                restoreApplicationGains: () -> Void) -> Bool {
        // These paths immediately hold or retire their application renderers.
        if self == .interrupted || self == .shutdown { fenceApplications() }
        guard release() else { return false }
        if self == .manual { restoreApplicationGains() }
        return true
    }
}

struct SystemOutputMonitoring {
    var volume: Bool
    var mute: Bool
}

@MainActor protocol SystemOutputBackend: AnyObject {
    var topologyEpoch: UInt64 { get }
    func startObserving(_ changed: @escaping @MainActor @Sendable () -> Void) -> Bool
    func stopObserving()
    func read() -> SystemOutputReading?
    func outputInventory() -> SystemOutputInventory?
    func switchOutput(uid: String, from device: SystemOutputDevice, epoch: UInt64) -> Bool
    func monitor(_ reading: SystemOutputReading?) -> SystemOutputMonitoring
    func write(_ change: SystemOutputChange, to device: SystemOutputDevice, epoch: UInt64) -> Bool
}

@MainActor final class SystemOutputModel: ObservableObject {
    @Published private(set) var state = SystemOutputControlState()
    enum MuteFeedback: Equatable { case pending, muted, unmuted, unavailable, unsupported, failed }
    private var shortcutFeedback: ((MuteFeedback) -> Void)?
    private var inputVisible = false
    private var muteUnavailable = MuteFeedback.unavailable
    private struct MuteRequest {
        let token: SystemOutputToken
        let target: Bool
        let reversal: Bool
    }
    private var pendingMute: MuteRequest?

    func setInputVisible(_ visible: Bool) {
        inputVisible = visible
        if visible { start() }
        else if shortcutFeedback == nil { stop() }
    }

    // The shortcut leases observation until confirmation, even if the panel closes.
    func performMuteShortcut(feedback: @escaping (MuteFeedback) -> Void) {
        if session != nil { refresh() }
        start()
        guard !state.switchPending, state.muted != nil, let token = state.token else {
            feedback(state.switchPending ? .unavailable : muteUnavailable)
            if !inputVisible && shortcutFeedback == nil { stop() }
            return
        }
        shortcutFeedback = feedback
        if !toggleNativeMute(token: token) { completeShortcut(.failed) }
        else if pendingMute != nil { feedback(.pending) }
    }

    private func completeShortcut(_ result: MuteFeedback) {
        guard let feedback = shortcutFeedback else { return }
        shortcutFeedback = nil
        feedback(result)
        if !inputVisible && session != nil { stop() }
    }

    // The shortcut always targets a fresh reading of the system input.
    // Never emulate a mute by capturing input or changing its level.
    @discardableResult func toggleNativeMute(token: SystemOutputToken? = nil) -> Bool {
        guard session != nil, pendingOutput == nil else { return false }
        if token == nil { refresh() }
        guard let muted = pendingMute?.target ?? state.muted, let current = state.token,
              token == nil || token == current else { return false }
        return setMute(!muted, token: current)
    }
    private let backend: any SystemOutputBackend
    private var session: UUID?
    private var device: SystemOutputDevice?
    private var volumeControl: OutputVolumeControl?
    private var epoch: UInt64?
    private var observing = false
    private var interactive = false
    private struct OutputRequest {
        let id = UUID()
        let uid: String
        let origin: SystemOutputDevice
    }
    private var pendingOutput: OutputRequest?
    private var confirmationTask: Task<Void, Never>?
    private let confirmationTimeout: Duration
    private let volumeFeedbackEnabled: () -> Bool
    private let playVolumeFeedback: () -> Void
    private struct VolumeRequest {
        let id = UUID()
        let device: SystemOutputDevice
        let epoch: UInt64
        let previous: Double
        let target: Double
        let dragID: UUID?
    }
    private var dragFeedback: (id: UUID, request: VolumeRequest)?
    private var pendingVolume: VolumeRequest?
    private var latestVolumeSubmission: UUID?
    private var volumeConfirmationTask: Task<Void, Never>?
    private var muteConfirmation: Task<Void, Never>?

    init(backend: any SystemOutputBackend, confirmationTimeout: Duration = .seconds(2),
         volumeFeedbackEnabled: @escaping () -> Bool = { false },
         playVolumeFeedback: @escaping () -> Void = {}) {
        self.backend = backend
        self.confirmationTimeout = confirmationTimeout
        self.volumeFeedbackEnabled = volumeFeedbackEnabled
        self.playVolumeFeedback = playVolumeFeedback
    }

    // A menu-bar speaker needs readings, never device choices or permission to write.
    func start(interactive: Bool = true) {
        if session != nil {
            guard self.interactive != interactive else { return }
            if observing {
                endInteraction()
                self.interactive = interactive
                refresh()
                return
            }
            // A failed system subscription cannot notify us when it recovers.
            stop()
        }
        self.interactive = interactive
        let session = UUID()
        self.session = session
        observing = backend.startObserving { [weak self] in
            guard let self, self.session == session else { return }
            self.refresh()
        }
        refresh()
    }

    private func endInteraction() {
        muteConfirmation?.cancel()
        muteConfirmation = nil
        pendingMute = nil
        finishOutputRequest()
        finishVolumeRequest()
        latestVolumeSubmission = nil
        dragFeedback = nil
        // Invalidate prior control tokens and errors even on the same device.
        device = nil
        volumeControl = nil
        epoch = nil
    }

    func stop() {
        guard session != nil else { return }
        session = nil
        observing = false
        interactive = false
        endInteraction()
        backend.stopObserving()
        state = SystemOutputControlState()
        inputVisible = false
        completeShortcut(.failed)
    }

    func selectOutput(uid: String, expectedToken: SystemOutputToken) {
        guard pendingMute == nil, observing, expectedToken == state.selectionToken, pendingOutput == nil,
              let device, let epoch, uid != device.uid else { return }
        guard state.outputDevices.contains(where: { $0.uid == uid }),
              backend.topologyEpoch == epoch,
              backend.read()?.device == device, backend.topologyEpoch == epoch else {
            refresh(selectionFailed: true)
            return
        }
        finishVolumeRequest()
        latestVolumeSubmission = nil
        dragFeedback = nil
        let request = OutputRequest(uid: uid, origin: device)
        pendingOutput = request
        var pendingState = state
        pendingState.switchPending = true
        pendingState.selectionToken = nil
        pendingState.token = nil
        pendingState.issue = nil
        state = pendingState

        let accepted = backend.switchOutput(uid: uid, from: device, epoch: epoch)
        guard pendingOutput?.id == request.id else { return }
        guard accepted else {
            finishOutputRequest()
            refresh(selectionFailed: true)
            return
        }
        refresh()
        guard pendingOutput?.id == request.id else { return }
        confirmationTask = Task { [weak self, confirmationTimeout] in
            do { try await Task.sleep(for: confirmationTimeout) } catch { return }
            guard let self, self.pendingOutput?.id == request.id else { return }
            self.refresh()
            if self.pendingOutput?.id == request.id {
                self.finishOutputRequest()
                self.refresh(selectionFailed: true)
            }
        }
    }

    private func finishOutputRequest() {
        pendingOutput = nil
        confirmationTask?.cancel()
        confirmationTask = nil
    }

    @discardableResult func setVolume(_ value: Double, token: SystemOutputToken, dragID: UUID? = nil) -> Bool {
        dragFeedback = nil
        guard value.isFinite, (0...1).contains(value), state.volume != nil,
              let (device, epoch, live) = currentReading(token: token), let previous = live.volume,
              !volumeMatches(previous, value) || pendingVolume != nil else { return false }
        finishVolumeRequest()
        let request = VolumeRequest(device: device, epoch: epoch, previous: previous, target: value, dragID: dragID)
        latestVolumeSubmission = request.id
        let accepted = backend.write(.volume(value), to: device, epoch: epoch)
        guard latestVolumeSubmission == request.id else { return false }
        guard accepted else {
            refresh(writeResult: (device, .volumeWriteFailed))
            return false
        }
        pendingVolume = request
        refresh(writeResult: (device, nil), feedbackID: dragID == nil ? request.id : nil)
        if let dragID, latestVolumeSubmission == request.id, state.token == token,
           pendingVolume == nil, state.issue == nil,
           state.volume.map({ volumeMatches($0, value) }) == true {
            dragFeedback = (dragID, request)
        }
        if pendingVolume?.id == request.id {
            volumeConfirmationTask = Task { [weak self, confirmationTimeout] in
                do { try await Task.sleep(for: confirmationTimeout) } catch { return }
                guard let self, pendingVolume?.id == request.id else { return }
                refresh(finalVolumeCheck: request.id)
                if pendingVolume?.id == request.id {
                    finishVolumeRequest()
                    refresh(writeResult: (device, .volumeUnconfirmed))
                }
            }
        }
        return true
    }

    private func finishVolumeRequest() {
        pendingVolume = nil
        volumeConfirmationTask?.cancel()
        volumeConfirmationTask = nil
    }

    private func volumeMatches(_ value: Double, _ requested: Double) -> Bool {
        // HAL's native scalar is Float32. Allow its conversion error, not a different reported level.
        abs(value - requested) <= 0.000_001
    }

    func pressMuteButton(target: Bool, token: SystemOutputToken) {
        setMute(pendingMute.map { !$0.target } ?? target, token: token)
    }

    @discardableResult func setMute(_ muted: Bool, token: SystemOutputToken) -> Bool {
        guard state.muted != nil, let (device, epoch, live) = currentReading(token: token),
              let current = live.muted, (pendingMute?.target ?? current) != muted else { return false }
        muteConfirmation?.cancel()
        // Two quick presses can return to the old reading before HAL has
        // applied the first write. Never treat that reading as confirmation.
        pendingMute = MuteRequest(token: token, target: muted, reversal: pendingMute != nil)
        let success = backend.write(.mute(muted), to: device, epoch: epoch)
        if !success { pendingMute = nil }
        refresh(writeResult: (device, success ? nil : .muteWriteFailed))
        if !success { completeShortcut(.failed) }
        if pendingMute != nil {
            muteConfirmation = Task { [weak self, confirmationTimeout] in
                do { try await Task.sleep(for: confirmationTimeout) } catch { return }
                self?.refresh(finalMuteCheck: true)
            }
        }
        return success
    }

    private func currentReading(token: SystemOutputToken) -> (SystemOutputDevice, UInt64, SystemOutputReading)? {
        guard observing, pendingOutput == nil, token == state.token, let device, let epoch else { return nil }
        guard backend.topologyEpoch == epoch,
              let live = backend.read(), live.device == device, backend.topologyEpoch == epoch else {
            refresh()
            return nil
        }
        // Preserve the real value if it changed externally between UI actions.
        if live.activeControl != volumeControl || live.volume != state.volume || live.muted != state.muted {
            refresh()
            guard token == state.token, backend.topologyEpoch == epoch,
                  let latest = backend.read(), latest.device == device,
                  state.volume == nil || latest.activeControl == volumeControl,
                  token == state.token, backend.topologyEpoch == epoch else { return nil }
            return (device, epoch, latest)
        }
        return (device, epoch, live)
    }

    private func monitoredReading() -> SystemOutputReading? {
        var reading = backend.read()
        muteUnavailable = .unavailable
        // Rebind once if a device changed controls while installing its listeners.
        // Never publish a level backed by a listener for a different property.
        for attempt in 0...1 {
            let monitoring = backend.monitor(observing ? reading : nil)
            guard var current = reading else { return nil }
            if monitoring.volume || monitoring.mute {
                guard let confirmed = backend.read(), confirmed.device == current.device else { return nil }
                let changed = current.activeControl != confirmed.activeControl ||
                    (current.muted == nil) != (confirmed.muted == nil)
                if changed && attempt == 0 {
                    reading = confirmed
                    continue
                }
                current = confirmed
            }
            if !observing || !monitoring.volume || current.activeControl != reading?.activeControl {
                current.volume = nil
            }
            if observing && current.muted == nil && !current.muteReadFailed { muteUnavailable = .unsupported }
            if !observing || !monitoring.mute { current.muted = nil }
            return current
        }
        return nil
    }

    private func refresh(writeResult: (device: SystemOutputDevice, issue: SystemOutputIssue?)? = nil,
                         selectionFailed: Bool = false, feedbackID: UUID? = nil, finalVolumeCheck: UUID? = nil, finalMuteCheck: Bool = false) {
        guard let session else { return }
        let before = backend.topologyEpoch
        var inventory = interactive ? backend.outputInventory() : nil
        var reading = monitoredReading()
        let after = backend.topologyEpoch
        if before != after {
            reading = nil
            inventory = nil
        }
        var switchFailed = selectionFailed
        if let request = pendingOutput {
            if reading?.device.uid == request.uid {
                finishOutputRequest()
            } else if reading.map({ $0.device != request.origin }) == true
                || inventory.map({ !$0.options.contains(where: { $0.uid == request.uid }) }) == true {
                finishOutputRequest()
                switchFailed = true
            }
        }
        let sameTarget = reading?.device == device && epoch == after
        let sameControls = volumeControl == reading?.activeControl
            && (state.muted != nil) == (reading?.muted != nil)
        let canAdjust = interactive && observing && pendingOutput == nil && (reading?.volume != nil || reading?.muted != nil)
        let token = canAdjust ? (sameTarget && sameControls ? state.token : nil)
            ?? SystemOutputToken(identity: UUID()) : nil
        var issue = sameTarget && sameControls ? state.issue : nil
        if let writeResult, sameControls, writeResult.device == reading?.device { issue = writeResult.issue }
        if switchFailed { issue = .selectionFailed }
        var feedbackRequest: VolumeRequest?
        if let request = pendingVolume {
            if reading?.device != request.device || request.epoch != after || !sameControls || token == nil {
                finishVolumeRequest()
            } else if let volume = reading?.volume {
                // A reversal can match the old device value before either write has landed.
                // Keep observing through the confirmation deadline in that ambiguous case.
                let reversal = volumeMatches(request.previous, request.target)
                if volumeMatches(volume, request.target) {
                    if !reversal || finalVolumeCheck == request.id {
                        if feedbackID == request.id && !reversal { feedbackRequest = request }
                        finishVolumeRequest()
                        if issue == .volumeUnconfirmed { issue = nil }
                    }
                } else if request.dragID == nil && !volumeMatches(volume, request.previous) {
                    // Only discrete writes can fail immediately. Earlier slider writes
                    // may still be arriving, so drags get the full confirmation window.
                    issue = .volumeUnconfirmed
                    finishVolumeRequest()
                }
            } else {
                finishVolumeRequest()
            }
        }
        var muteResult: MuteFeedback?
        if let request = pendingMute {
            let confirmed = token == request.token && reading?.muted == request.target
            if token != request.token || finalMuteCheck || (confirmed && !request.reversal) {
                muteConfirmation?.cancel()
                muteConfirmation = nil
                pendingMute = nil
                if !confirmed && token == request.token { issue = .muteWriteFailed }
                muteResult = confirmed ? (request.target ? .muted : .unmuted) : .failed
            }
        }
        let options = inventory?.options ?? []
        let canSelect = observing && pendingOutput == nil && pendingMute == nil && reading != nil
            && inventory?.canSetDefault == true && !options.isEmpty
        let selectionToken = canSelect ? (sameTarget && options == state.outputDevices ? state.selectionToken : nil)
            ?? SystemOutputToken(identity: UUID()) : nil
        let next = SystemOutputControlState(
            deviceName: reading?.name, defaultUID: reading?.device.uid, outputDevices: options,
            selectionToken: selectionToken,
            switchPending: pendingOutput != nil, volume: reading?.volume, muted: reading?.muted,
            muteUnsupported: muteUnavailable == .unsupported, token: token,
            issue: issue
        )
        device = reading?.device
        volumeControl = reading?.activeControl
        epoch = after
        if next != state { state = next }
        if let muteResult { completeShortcut(muteResult) }
        if let feedbackRequest, let token {
            playFeedbackIfCurrent(feedbackRequest, token: token, session: session)
        }
    }

    // Hardware can still report the previous level when the next tick arrives.
    func pendingVolume(for gesture: UUID, token: SystemOutputToken) -> Double? {
        guard state.token == token, pendingVolume?.dragID == gesture else { return nil }
        return pendingVolume?.target
    }

    func finishVolumeDrag(_ id: UUID, token: SystemOutputToken) {
        guard let feedback = dragFeedback, feedback.id == id, let session else { return }
        dragFeedback = nil
        playFeedbackIfCurrent(feedback.request, token: token, session: session)
    }

    private func playFeedbackIfCurrent(_ request: VolumeRequest, token: SystemOutputToken, session: UUID) {
        if latestVolumeSubmission == request.id,
           self.session == session, state.token == token, pendingOutput == nil, volumeFeedbackEnabled(),
           backend.topologyEpoch == request.epoch,
           let live = backend.read(), live.device == request.device, live.activeControl == volumeControl,
           live.volume.map({ volumeMatches($0, request.target) }) == true,
           backend.topologyEpoch == request.epoch, latestVolumeSubmission == request.id,
           self.session == session, state.token == token, pendingOutput == nil {
            playVolumeFeedback()
        }
    }
}
