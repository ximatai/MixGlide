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

struct SystemOutputToken: Equatable, Hashable {
    let identity: UUID
}

struct SystemOutputControlState: Equatable {
    var deviceName: String?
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

    init(backend: any SystemOutputBackend) {
        self.backend = backend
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
        backend.stopObserving()
        device = nil
        epoch = nil
        state = SystemOutputControlState()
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
        guard observing, token == state.token, let device, let epoch else { return false }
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

    private func refresh(writeResult: (device: SystemOutputDevice, succeeded: Bool)? = nil) {
        guard session != nil else { return }
        let before = backend.topologyEpoch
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
        if before != after { reading = nil }
        let sameTarget = reading?.device == device && epoch == after
        let sameControls = (state.volume != nil) == (reading?.volume != nil)
            && (state.muted != nil) == (reading?.muted != nil)
        let interactive = observing && (reading?.volume != nil || reading?.muted != nil)
        let token = interactive ? (sameTarget && sameControls ? state.token : nil)
            ?? SystemOutputToken(identity: UUID()) : nil
        let failed = writeResult.map { $0.device == reading?.device && !$0.succeeded }
            ?? (sameTarget && state.writeFailed)
        let next = SystemOutputControlState(deviceName: reading?.name, volume: reading?.volume, muted: reading?.muted,
                                            token: token, writeFailed: failed)
        device = reading?.device
        epoch = after
        if next != state { state = next }
    }
}
