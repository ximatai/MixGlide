import Foundation

@MainActor private final class MockSystemOutput: SystemOutputBackend {
    var topologyEpoch: UInt64 = 0
    var reading: SystemOutputReading?
    var readHook: (() -> Void)?
    var monitorHook: (() -> Void)?
    var beforeWrite: (() -> Void)?
    var subscriber: (@MainActor @Sendable () -> Void)?
    var monitoring = SystemOutputMonitoring(volume: true, mute: true)
    var accepted = true
    var observingAvailable = true
    var deferReadback = false
    private(set) var attempts: [SystemOutputDevice] = []
    private(set) var writes: [(SystemOutputDevice, SystemOutputChange)] = []

    func startObserving(_ changed: @escaping @MainActor @Sendable () -> Void) -> Bool {
        subscriber = changed
        return observingAvailable
    }
    func stopObserving() { subscriber = nil }
    func monitor(_ reading: SystemOutputReading?) -> SystemOutputMonitoring {
        monitorHook?()
        return monitoring
    }

    func read() -> SystemOutputReading? {
        let result = reading
        readHook?()
        return result
    }

    func write(_ change: SystemOutputChange, to device: SystemOutputDevice, epoch: UInt64) -> Bool {
        beforeWrite?()
        attempts.append(device)
        guard accepted, topologyEpoch == epoch, reading?.device == device else { return false }
        writes.append((device, change))
        if !deferReadback {
            switch change {
            case let .volume(volume): reading?.volume = volume
            case let .mute(muted): reading?.muted = muted
            }
        }
        return true
    }

    func publish() { subscriber?() }
}

@main @MainActor struct SystemOutputChecks {
    static func main() {
        let a = SystemOutputDevice(objectID: 9, uid: "built-in")
        let b = SystemOutputDevice(objectID: 10, uid: "headphones")
        let retainedID = SystemOutputDevice(objectID: 9, uid: "replacement")
        let aReading = SystemOutputReading(device: a, name: "Speakers", volume: 0.25, muted: false)
        let bReading = SystemOutputReading(device: b, name: "Headphones", volume: 0.8, muted: nil)
        let mock = MockSystemOutput()
        mock.reading = aReading
        mock.monitorHook = { mock.reading?.volume = 0.35; mock.monitorHook = nil }
        let model = SystemOutputModel(backend: mock)
        model.start()
        let aToken = model.state.token!
        assert(model.state.volume == 0.35 && model.state.muted == false && mock.writes.isEmpty,
               "Use a read after observer registration to pick up an external change in the initial gap.")

        mock.reading?.volume = 0.6
        mock.reading?.muted = true
        mock.publish()
        assert(model.state.volume == 0.6 && model.state.muted == true && model.state.token == aToken)
        assert(mock.writes.isEmpty, "OS notifications do not write anything.")
        assert(!model.setVolume(.nan, token: aToken) && !model.setVolume(2, token: aToken))
        assert(!model.setVolume(0.6, token: aToken) && mock.attempts.isEmpty)
        assert(model.setMute(false, token: aToken) && model.state.muted == false)
        assert(mock.writes.last?.1 == .mute(false) && model.state.volume == 0.6)
        mock.reading?.muted = true
        assert(!model.setMute(true, token: aToken) && model.state.muted == true)
        mock.reading?.muted = false
        assert(!model.setMute(false, token: aToken) && model.state.muted == false)
        assert(mock.writes.count == 1, "A stale mute label must not invert a newer external action.")

        mock.reading = bReading
        assert(!model.setVolume(0.45, token: aToken), "A to B before the listener rejects a captured A gesture.")
        let bToken = model.state.token!
        assert(model.state.deviceName == "Headphones" && model.state.muted == nil && mock.writes.count == 1)
        assert(!model.setMute(true, token: bToken))
        assert(!model.setVolume(0.1, token: aToken) && mock.attempts.count == 1)
        mock.reading = nil
        mock.topologyEpoch += 1
        mock.publish()
        assert(model.state.token == nil && !model.setVolume(0.2, token: bToken))

        mock.reading = aReading
        mock.publish()
        let newA = model.state.token!
        mock.topologyEpoch += 2
        assert(!model.setVolume(0.3, token: newA), "An observed A to B to A invalidates the old gesture.")
        let beforeReuse = model.state.token!
        mock.reading = SystemOutputReading(device: retainedID, name: "Replacement", volume: 0.8, muted: true)
        assert(!model.setVolume(0.3, token: beforeReuse), "An object ID alone does not authorize a write.")
        assert(mock.attempts.count == 1)

        let beforeReadRace = model.state.token!
        mock.readHook = { mock.topologyEpoch += 1; mock.readHook = nil }
        assert(!model.setVolume(0.5, token: beforeReadRace) && mock.attempts.count == 1)
        let beforeWriteRace = model.state.token!
        mock.beforeWrite = { mock.topologyEpoch += 1; mock.reading = bReading; mock.beforeWrite = nil }
        assert(!model.setVolume(0.5, token: beforeWriteRace))
        assert(mock.attempts.last == retainedID && mock.writes.count == 1, "Never retry on B after a late switch.")

        mock.monitoring = SystemOutputMonitoring(volume: false, mute: true)
        mock.reading = aReading
        mock.publish()
        let muteOnly = model.state.token!
        assert(model.state.volume == nil && model.state.muted == false && !model.setVolume(0.5, token: muteOnly))
        mock.accepted = false
        assert(!model.setMute(true, token: muteOnly) && model.state.writeFailed && model.state.muted == false)
        mock.publish()
        assert(model.state.writeFailed, "A passive refresh does not erase the most recent write failure.")
        mock.accepted = true
        mock.deferReadback = true
        assert(model.setMute(true, token: muteOnly) && model.state.muted == false && !model.state.writeFailed)
        mock.reading?.muted = true
        mock.publish()
        assert(model.state.muted == true, "A later readback can confirm a delayed HAL write.")

        let afterStop = mock.subscriber!
        model.stop()
        afterStop()
        assert(model.state.token == nil && !model.setMute(true, token: muteOnly))
        mock.observingAvailable = false
        model.start()
        assert(model.state.deviceName == "Speakers" && model.state.token == nil)
        assert(!model.setMute(true, token: muteOnly))
        model.stop()
        print("PASS: mocked system output external updates, stale gestures, replacement/disconnect, independent controls, write failure, delayed readback and observer lifecycle")
    }
}
