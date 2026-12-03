import Foundation
import Combine

struct SystemOutputDevice: Equatable, Sendable {
    let objectID: UInt32
    let uid: String
}

struct SystemOutputReading: Equatable, Sendable {
    let device: SystemOutputDevice
    let name: String
    var volume: Double?
    var muted: Bool?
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

struct SystemOutputControlState: Equatable {
    var deviceName: String?
    var defaultUID: String?
    var outputDevices: [SystemOutputOption] = []
    var selectionToken: SystemOutputToken?
    var canSelectOutput: Bool { selectionToken != nil }
    var switchPending = false
    var volume: Double?
    var muted: Bool?
    var token: SystemOutputToken?
    var writeFailed = false
}

enum SystemOutputChange: Equatable {
    case volume(Double)
    case mute(Bool)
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
    private let backend: any SystemOutputBackend
    private var session: UUID?
    private var device: SystemOutputDevice?
    private var epoch: UInt64?
    private var observing = false
    private struct OutputRequest {
        let id = UUID()
        let uid: String
        let origin: SystemOutputDevice
    }
    private var pendingOutput: OutputRequest?
    private var confirmationTask: Task<Void, Never>?
    private let confirmationTimeout: Duration

    init(backend: any SystemOutputBackend, confirmationTimeout: Duration = .seconds(2)) {
        self.backend = backend
        self.confirmationTimeout = confirmationTimeout
    }

    func start() {
        guard session == nil else { return }
        let session = UUID()
        self.session = session
        observing = backend.startObserving { [weak self] in
            guard let self, self.session == session else { return }
            self.refresh()
        }
        refresh()
    }

    func stop() {
        guard session != nil else { return }
        session = nil
        observing = false
        finishOutputRequest()
        backend.stopObserving()
        device = nil
        epoch = nil
        state = SystemOutputControlState()
    }

    func selectOutput(uid: String, expectedToken: SystemOutputToken) {
        guard observing, expectedToken == state.selectionToken, pendingOutput == nil,
              let device, let epoch, uid != device.uid else { return }
        guard state.outputDevices.contains(where: { $0.uid == uid }),
              backend.topologyEpoch == epoch,
              backend.read()?.device == device, backend.topologyEpoch == epoch else {
            refresh(selectionFailed: true)
            return
        }
        let request = OutputRequest(uid: uid, origin: device)
        pendingOutput = request
        var pendingState = state
        pendingState.switchPending = true
        pendingState.selectionToken = nil
        pendingState.token = nil
        pendingState.writeFailed = false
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

    @discardableResult func setVolume(_ value: Double, token: SystemOutputToken) -> Bool {
        guard value.isFinite, (0...1).contains(value), state.volume != nil else { return false }
        return perform(token: token) { live in
            guard let current = live.volume, current != value else { return nil }
            return .volume(value)
        }
    }

    @discardableResult func setMute(_ muted: Bool, token: SystemOutputToken) -> Bool {
        guard state.muted != nil else { return false }
        return perform(token: token) { live in
            guard let current = live.muted, current != muted else { return nil }
            return .mute(muted)
        }
    }

    private func perform(token: SystemOutputToken,
                         change: (SystemOutputReading) -> SystemOutputChange?) -> Bool {
        guard observing, pendingOutput == nil, token == state.token, let device, let epoch else { return false }
        guard backend.topologyEpoch == epoch,
              let live = backend.read(), live.device == device,
              backend.topologyEpoch == epoch else {
            refresh()
            return false
        }
        guard let operation = change(live) else {
            refresh()
            return false
        }
        let success = backend.write(operation, to: device, epoch: epoch)
        // Never publish an optimistic value, and never retry against a new default device.
        refresh(writeResult: (device, success))
        return success
    }

    private func refresh(writeResult: (device: SystemOutputDevice, succeeded: Bool)? = nil,
                         selectionFailed: Bool = false) {
        guard session != nil else { return }
        let before = backend.topologyEpoch
        var inventory = backend.outputInventory()
        var reading = backend.read()
        let monitoring = backend.monitor(observing ? reading : nil)
        if (monitoring.volume || monitoring.mute), let first = reading {
            // An external change just before the listener was installed may not
            // deliver an event. Publish a read made after the subscription.
            let confirmed = backend.read()
            reading = confirmed?.device == first.device ? confirmed : nil
        }
        if !observing || !monitoring.volume { reading?.volume = nil }
        if !observing || !monitoring.mute { reading?.muted = nil }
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
        let sameControls = (state.volume != nil) == (reading?.volume != nil)
            && (state.muted != nil) == (reading?.muted != nil)
        let interactive = observing && pendingOutput == nil && (reading?.volume != nil || reading?.muted != nil)
        let token = interactive ? (sameTarget && sameControls ? state.token : nil)
            ?? SystemOutputToken(identity: UUID()) : nil
        let failed = switchFailed || (writeResult.map { $0.device == reading?.device && !$0.succeeded }
            ?? (sameTarget && state.writeFailed))
        let options = inventory?.options ?? []
        let canSelect = observing && pendingOutput == nil && reading != nil
            && inventory?.canSetDefault == true && !options.isEmpty
        let selectionToken = canSelect ? (sameTarget && options == state.outputDevices ? state.selectionToken : nil)
            ?? SystemOutputToken(identity: UUID()) : nil
        let next = SystemOutputControlState(
            deviceName: reading?.name, defaultUID: reading?.device.uid, outputDevices: options,
            selectionToken: selectionToken,
            switchPending: pendingOutput != nil, volume: reading?.volume, muted: reading?.muted, token: token,
            writeFailed: failed
        )
        device = reading?.device
        epoch = after
        if next != state { state = next }
    }
}
