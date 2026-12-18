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
    private(set) var starts = 0
    private(set) var inventories = 0
    var deferReadback = false
    var inventory: SystemOutputInventory?
    var acceptSwitch = true
    var afterSwitchWrite: (() -> Void)?
    private(set) var switchAttempts: [String] = []
    private(set) var attempts: [SystemOutputDevice] = []
    private(set) var writes: [(SystemOutputDevice, SystemOutputChange)] = []

    func startObserving(_ changed: @escaping @MainActor @Sendable () -> Void) -> Bool {
        starts += 1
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

    func outputInventory() -> SystemOutputInventory? { inventories += 1; return inventory }
    func switchOutput(uid: String, from device: SystemOutputDevice, epoch: UInt64) -> Bool {
        switchAttempts.append(uid)
        guard acceptSwitch && topologyEpoch == epoch && reading?.device == device
            && inventory?.canSetDefault == true && inventory?.options.contains(where: { $0.uid == uid }) == true else { return false }
        afterSwitchWrite?()
        return true
    }

    func publish() { subscriber?() }
}

@main @MainActor struct SystemOutputChecks {
    static func main() async {
        checkSpeakerObservation()
        checkVolumeControlFallback()
        await checkSelection()
        checkVolumeAndMute()
        await checkInputShortcut()
        checkSoftwareVolume()
        checkSoftwareOutputExit()
        checkVolumeDrag()
        await checkDelayedDrag()
        await checkConfirmedVolumeFeedback()
    }

    // A busy CI host may schedule the test before the model's timeout task.
    // Wait for the transition under test, with a separate bound for a stuck task.
    private static func waitForTransition(_ description: String, until done: () -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !done() {
            guard ContinuousClock.now < deadline else { fatalError("Timed out waiting for \(description)") }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private static func checkVolumeControlFallback() {
        let main = OutputVolumeControl.read { _ in 0.25 }
        assert(main?.control == .main && main?.value == 0.25)
        for invalid: Float? in [nil, .nan, .infinity, -1, 2] {
            let fallback = OutputVolumeControl.read { $0 == .main ? invalid : 0.3125 }
            assert(fallback?.control == .virtualMain && fallback?.value == 0.3125)
        }
        assert(OutputVolumeControl.read { _ in nil } == nil)
        let mock = MockSystemOutput()
        let model = SystemOutputModel(backend: mock)
        let device = SystemOutputDevice(objectID: 1, uid: "A")
        mock.reading = SystemOutputReading(device: device, name: "A", volume: 0.3125, muted: false)
        mock.inventory = SystemOutputInventory(options: [.init(uid: "A", name: "A"),
                                                        .init(uid: "B", name: "B")], canSetDefault: true)
        var registrations = 0
        mock.monitorHook = {
            registrations += 1
            mock.reading?.volumeControl = .virtualMain
        }
        model.start()
        mock.monitorHook = nil
        let token = model.state.token!
        let selection = model.state.selectionToken!
        assert(registrations == 2 && model.state.volume == 0.3125)
        assert(model.setVolume(0.5, token: token))
        mock.reading?.volumeControl = .main
        assert(!model.setVolume(0.6, token: token) && mock.writes.count == 1)
        assert(model.state.token != token && model.setVolume(0.4, token: model.state.token!))
        assert(model.state.selectionToken == selection)
        mock.afterSwitchWrite = { mock.reading?.volumeControl = .virtualMain }
        model.selectOutput(uid: "B", expectedToken: selection)
        assert(model.state.switchPending && model.state.issue == nil)
        mock.reading = .init(device: .init(objectID: 2, uid: "B"), name: "B", volume: 0.5, muted: false)
        mock.publish()
        assert(model.state.defaultUID == "B" && !model.state.switchPending && model.state.issue == nil)
        registrations = 0
        mock.monitorHook = {
            registrations += 1
            mock.reading?.volumeControl = registrations == 1 ? .virtualMain : .main
        }
        mock.publish()
        assert(registrations == 2 && model.state.volume == nil && model.state.muted == false)
        mock.monitorHook = nil
        mock.publish()
        assert(model.state.volume == 0.5)
        mock.monitoring.volume = false
        mock.publish()
        assert(model.state.volume == nil && model.state.muted == false)
        model.stop()
        print("PASS: virtual volume fallback, bounded listener recovery, stale gestures and pending switches")
    }

    private static func checkSpeakerObservation() {
        let mock = MockSystemOutput()
        let device = SystemOutputDevice(objectID: 1, uid: "A")
        mock.reading = SystemOutputReading(device: device, name: "A", volume: 0.5, muted: false)
        mock.inventory = SystemOutputInventory(options: [.init(uid: "A", name: "A"),
                                                        .init(uid: "B", name: "B")], canSetDefault: true)
        let model = SystemOutputModel(backend: mock)
        mock.observingAvailable = false
        model.start(interactive: false)
        assert(model.state.volume == nil && mock.inventories == 0)
        mock.observingAvailable = true
        model.start()
        assert(mock.starts == 2 && model.state.volume == 0.5)
        let control = model.state.token!
        let selection = model.state.selectionToken!
        mock.accepted = false
        assert(!model.setMute(true, token: control) && model.state.issue == .muteWriteFailed)
        let before = mock.inventories
        model.start(interactive: false)
        mock.accepted = true
        mock.reading?.volume = 0.9
        mock.publish()
        assert(model.state.volume == 0.9 && model.state.issue == nil)
        assert(model.state.token == nil && model.state.selectionToken == nil && mock.inventories == before)
        assert(!model.setVolume(0.1, token: control))
        model.start()
        assert(mock.starts == 2 && mock.inventories > before && model.state.issue == nil)
        assert(model.state.token != control && model.state.selectionToken != selection)
        model.selectOutput(uid: "B", expectedToken: selection)
        assert(!model.setMute(true, token: control) && mock.writes.isEmpty && mock.switchAttempts.isEmpty)
        model.selectOutput(uid: "B", expectedToken: model.state.selectionToken!)
        assert(model.state.switchPending)
        model.start(interactive: false)
        model.start()
        assert(!model.state.switchPending && model.state.canSelectOutput && model.state.token != nil)
        model.stop()
        assert(mock.subscriber == nil)
        print("PASS: speaker observation recovery, no background inventory, fresh panel controls and errors")
    }

    private static func checkVolumeDrag() {
        let mock = MockSystemOutput()
        let a = SystemOutputDevice(objectID: 11, uid: "a")
        mock.reading = SystemOutputReading(device: a, name: "A", volume: 0.2, muted: false)
        var played = 0
        let model = SystemOutputModel(backend: mock, volumeFeedbackEnabled: { true },
                                      playVolumeFeedback: { played += 1 })
        model.start()
        defer { model.stop() }
        let token = model.state.token!, drag = UUID()
        for value in [0.3, 0.5, 0.4] {
            assert(model.setVolume(value, token: token, dragID: drag))
            assert(mock.reading?.volume == value && played == 0)
        }
        model.finishVolumeDrag(UUID(), token: token)
        assert(played == 0)
        model.finishVolumeDrag(drag, token: token)
        model.finishVolumeDrag(drag, token: token)
        assert(played == 1 && mock.writes.count == 3)
        mock.deferReadback = true
        let back = UUID()
        assert(model.setVolume(0.7, token: token, dragID: back))
        assert(model.setVolume(0.4, token: token, dragID: back))
        assert(mock.writes.last?.1 == .volume(0.4))
        model.finishVolumeDrag(back, token: token)
        mock.deferReadback = false
        let interrupted = UUID()
        assert(model.setVolume(0.6, token: token, dragID: interrupted))
        let count = played
        mock.topologyEpoch += 1
        model.finishVolumeDrag(interrupted, token: token)
        assert(!model.setVolume(0.8, token: token, dragID: interrupted))
        assert(played == count && mock.reading?.volume == 0.6)
        print("PASS: live drag writes, single release feedback, pending reversal and stale device cancellation")
    }

    private static func checkDelayedDrag() async {
        let mock = MockSystemOutput()
        mock.reading = SystemOutputReading(device: SystemOutputDevice(objectID: 11, uid: "a"),
                                           name: "A", volume: 0.2, muted: false)
        mock.deferReadback = true
        var played = 0
        let model = SystemOutputModel(backend: mock, confirmationTimeout: .milliseconds(40),
                                      volumeFeedbackEnabled: { true }, playVolumeFeedback: { played += 1 })
        model.start()
        defer { model.stop() }
        let token = model.state.token!
        func drag(_ values: [Double]) {
            let id = UUID()
            for value in values {
                precondition(model.setVolume(value, token: token, dragID: id))
                precondition(model.pendingVolume(for: id, token: token) == value)
                precondition(model.pendingVolume(for: UUID(), token: token) == nil)
                precondition(model.pendingVolume(for: id, token: .init(identity: UUID())) == nil)
            }
            model.finishVolumeDrag(id, token: token)
        }
        func report(_ value: Double) {
            mock.reading?.volume = value
            mock.publish()
        }
        drag([0.4, 0.6])
        report(0.4)
        precondition(model.state.issue == nil)
        report(0.6)
        precondition(model.state.issue == nil && model.state.volume == 0.6)
        drag([0.7, 0.6])
        precondition(played == 0)
        report(0.7)
        report(0.6)
        try? await Task.sleep(for: .milliseconds(90))
        precondition(model.state.issue == nil && played == 0)
        drag([0.8, 0.6])
        report(0.8)
        await waitForTransition("failed reversal") { model.state.issue == .volumeUnconfirmed }
        precondition(model.state.volume == 0.8 && played == 0)
        drag([0.3, 0.8])
        mock.topologyEpoch += 1
        report(0.3)
        try? await Task.sleep(for: .milliseconds(90))
        precondition(model.state.issue == nil && played == 0)
        print("PASS: intermediate drag notifications, delayed reversal success/failure and device change")
    }

    private static func checkConfirmedVolumeFeedback() async {
        let a = SystemOutputDevice(objectID: 11, uid: "a")
        let b = SystemOutputDevice(objectID: 12, uid: "b")
        let mock = MockSystemOutput()
        mock.reading = SystemOutputReading(device: a, name: "A", volume: 0.25, muted: false)
        var feedbackEnabled = false
        var played = 0
        let model = SystemOutputModel(backend: mock, confirmationTimeout: .milliseconds(20),
                                      volumeFeedbackEnabled: { feedbackEnabled },
                                      playVolumeFeedback: { played += 1 })
        model.start()
        let token = model.state.token!
        assert(model.setVolume(0.35, token: token) && played == 0)
        feedbackEnabled = true
        assert(model.setVolume(0.5, token: token) && played == 1)
        mock.publish()
        assert(!model.setVolume(0.5, token: token) && played == 1)
        mock.accepted = false
        assert(!model.setVolume(0.3, token: token) && model.state.issue == .volumeWriteFailed && played == 1)
        mock.accepted = true
        mock.deferReadback = true
        assert(model.setVolume(0.35, token: token) && played == 1)
        mock.reading?.volume = 0.4
        mock.publish()
        assert(model.state.issue == .volumeUnconfirmed && played == 1)
        assert(model.setVolume(0.45, token: token))
        mock.reading?.volume = 0.45
        mock.publish()
        assert(model.state.issue == nil && played == 1, "A later HAL notification carries no user request identity.")
        assert(model.setVolume(0.55, token: token))
        assert(model.state.issue == nil && played == 1)
        await waitForTransition("volume confirmation timeout") { model.state.issue != nil }
        assert(model.state.issue == .volumeUnconfirmed && played == 1)
        assert(model.setVolume(0.6, token: token))
        mock.topologyEpoch += 1
        mock.reading = SystemOutputReading(device: b, name: "B", volume: 0.6, muted: false)
        mock.publish()
        assert(!model.setVolume(0.7, token: token) && model.state.issue == nil && played == 1)
        print("PASS: native feedback is once per confirmed user write; rejection, timeout, mismatch, and topology changes stay silent")
    }

    private static func checkSoftwareOutputExit() {
        func outcome(_ reason: SoftwareOutputExit, released: Bool) -> (Bool, [String]) {
            var events: [String] = []
            let success = reason.finish(fenceApplications: { events.append("fence") }, release: {
                events.append("release")
                return released
            }, restoreApplicationGains: { events.append("restore") })
            return (success, events)
        }
        assert(outcome(.manual, released: true).1 == ["release", "restore"])
        let failed = outcome(.manual, released: false)
        assert(!failed.0 && failed.1 == ["release"], "A failed release cannot restore positive gain.")
        assert(outcome(.deviceChanged, released: true).1 == ["release"])
        assert(outcome(.interrupted, released: true).1 == ["fence", "release"])
        assert(outcome(.shutdown, released: false).1 == ["fence", "release"])
        print("PASS: software exit orders manual close, device change, sleep/inventory loss, failure, and shutdown")
    }

    private static func checkSoftwareVolume() {
        var software = SoftwareOutputState(uid: "display")
        assert(!software.apply(.volume(0.4), token: software.token))
        assert(software.gain(forApplicationGain: 0.5, outputUID: "display") == 0.5)
        software.phase = .active
        assert(!software.apply(.volume(.nan), token: software.token))
        assert(!software.apply(.volume(-1), token: software.token))
        assert(!software.apply(.mute(true), token: SoftwareOutputState(uid: "display").token))
        assert(software.apply(.volume(0.4), token: software.token))
        assert(software.gain(forApplicationGain: 0.5, outputUID: "display") == 0.2)
        assert(software.gain(forApplicationGain: 0.5, outputUID: "headphones") == 0.5)
        assert(software.apply(.mute(true), token: software.token) && software.volume == 0.4)
        assert(software.gain(forApplicationGain: 0.5, outputUID: "display") == 0)
        assert(software.gain(forApplicationGain: 0.5, outputUID: "headphones") == 0.5)
        let remembered = SoftwareVolumePreference(software)!
        let next = SoftwareOutputState(uid: "display", preference: remembered)
        assert(next.phase == .checking && next.muted && next.volume == 0.4 && next.token != software.token)
        assert(SoftwareVolumePreference(next) == nil && next.gain(forApplicationGain: 1, outputUID: "display") == 1)
        assert(software.apply(.mute(false), token: software.token) && software.gain == 0.4)
        var stopped = software
        stopped.markUnavailable("lost signal")
        assert(stopped.interruptedAttenuation && SoftwareVolumePreference(stopped) == nil)
        var timedOut = next
        timedOut.markUnavailable("no signal")
        assert(!timedOut.interruptedAttenuation)
        software.phase = .releaseUnconfirmed("cleanup")
        assert(software.returningToOriginalVolumeMayBeLouder)
        software.phase = .unavailable("disconnected")
        assert(!software.returningToOriginalVolumeMayBeLouder)
        assert(!software.apply(.volume(0.2), token: software.token))
        assert(software.gain(forApplicationGain: 0.5, outputUID: "display") == 0.5)
        print("PASS: software volume combines gain only on its output, preserves mute level, and rejects stale gestures")
    }

    private static func checkInputShortcut() async {
        let backend = MockSystemOutput()
        let mic = SystemOutputDevice(objectID: 14, uid: "mic")
        backend.reading = SystemOutputReading(device: mic, name: "Input", volume: 0.4, muted: false)
        let model = SystemOutputModel(backend: backend, confirmationTimeout: .milliseconds(10))
        assert(!model.toggleNativeMute())
        model.start()
        assert(model.toggleNativeMute() && model.state.muted == true)
        assert(backend.writes.last?.1 == .mute(true) && model.state.volume == 0.4)
        backend.reading?.muted = nil
        assert(!model.toggleNativeMute() && backend.writes.count == 1, "No software mute fallback")
        backend.reading?.muted = false
        backend.deferReadback = true
        assert(model.toggleNativeMute())
        try? await Task.sleep(for: .milliseconds(60))
        assert(model.state.muted == false && model.state.issue == .muteWriteFailed)
        model.stop()
        assert(!model.toggleNativeMute())
        var results: [SystemOutputModel.MuteFeedback] = []
        func press() { model.performMuteShortcut { results.append($0) } }
        backend.reading?.muted = true
        model.setInputVisible(true)
        press()
        model.setInputVisible(false)
        press()
        assert(backend.writes.suffix(2).map { $0.1 } == [.mute(false), .mute(true)])
        assert(results == [.pending, .pending] && backend.subscriber != nil)
        backend.reading?.muted = false
        backend.publish()
        backend.reading?.muted = true
        backend.publish()
        try? await Task.sleep(for: .milliseconds(60))
        assert(results.last == .muted && backend.subscriber == nil)
        model.setInputVisible(true)
        press()
        backend.reading?.muted = false
        backend.publish()
        assert(results.last == .unmuted)
        backend.reading?.muted = true
        backend.publish()
        try? await Task.sleep(for: .milliseconds(60))
        assert(model.state.issue == nil && model.state.muted == true)
        press()
        backend.topologyEpoch += 1
        backend.publish()
        assert(results.last == .failed)
        model.setInputVisible(false)
        backend.reading?.muted = nil
        press()
        assert(results.last == .unsupported && backend.subscriber == nil)
        backend.reading?.muteReadFailed = true
        press()
        assert(results.last == .unavailable)
        backend.reading = nil
        press()
        assert(results.last == .unavailable && backend.subscriber == nil)
        print("PASS: rapid microphone reversal, panel closure, external change, topology and unavailable input")
        print("PASS: native microphone shortcut, unsupported mute, delayed rejection and session teardown")
    }

    private static func checkVolumeAndMute() {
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

    private static func checkSelection() async {
        let a = SystemOutputDevice(objectID: 9, uid: "built-in")
        let b = SystemOutputDevice(objectID: 10, uid: "display")
        let c = SystemOutputDevice(objectID: 11, uid: "headset")
        let speaker = SystemOutputReading(device: a, name: "Speakers", volume: 0.25, muted: false)
        let display = SystemOutputReading(device: b, name: "Display", volume: nil, muted: nil)
        let headset = SystemOutputReading(device: c, name: "Headset", volume: nil, muted: true)
        let options = [speaker, display, headset].map { SystemOutputOption(uid: $0.device.uid, name: $0.name) }
        let mock = MockSystemOutput()
        mock.reading = speaker
        mock.inventory = SystemOutputInventory(options: options, canSetDefault: true)
        let model = SystemOutputModel(backend: mock)
        model.start()
        assert(model.state.defaultUID == a.uid && model.state.outputDevices == options && model.state.canSelectOutput)
        func choose(_ model: SystemOutputModel, _ uid: String) {
            if let token = model.state.selectionToken { model.selectOutput(uid: uid, expectedToken: token) }
        }
        let oldMenu = model.state.selectionToken!
        mock.reading = display
        mock.topologyEpoch += 1
        mock.publish()
        mock.reading = speaker
        mock.topologyEpoch += 1
        mock.publish()
        model.selectOutput(uid: b.uid, expectedToken: oldMenu)
        assert(mock.switchAttempts.isEmpty, "A menu token from before A to B to A is invalid.")
        let beforeNewObject = model.state.selectionToken!
        let replacement = SystemOutputDevice(objectID: 12, uid: a.uid)
        mock.reading = SystemOutputReading(device: replacement, name: speaker.name, volume: 0.25, muted: false)
        mock.publish()
        model.selectOutput(uid: b.uid, expectedToken: beforeNewObject)
        assert(mock.switchAttempts.isEmpty, "The same UID with a replacement object does not validate an old menu.")
        mock.reading = speaker
        mock.publish()
        let beforeReopen = model.state.selectionToken!
        model.stop()
        model.start()
        model.selectOutput(uid: b.uid, expectedToken: beforeReopen)
        assert(mock.switchAttempts.isEmpty, "A closed panel's menu token cannot write in a reopened session.")
        let oldDrag = model.state.token!
        choose(model, a.uid)
        assert(mock.switchAttempts.isEmpty && model.state.token == oldDrag, "Picking the current device is a no-op.")
        choose(model, b.uid)
        assert(mock.switchAttempts == [b.uid] && model.state.defaultUID == a.uid,
               "A successful setter alone must not change the reported selection.")
        assert(model.state.switchPending && !model.state.canSelectOutput && model.state.token == nil)
        assert(!model.setVolume(0.5, token: oldDrag) && !model.setMute(true, token: oldDrag))
        choose(model, c.uid)
        assert(mock.switchAttempts == [b.uid], "Do not queue a second selection behind a pending request.")

        mock.reading = display
        mock.topologyEpoch += 1
        mock.publish()
        assert(!model.state.switchPending && !model.state.writeFailed && model.state.canSelectOutput)
        assert(model.state.defaultUID == b.uid && model.state.volume == nil && model.state.muted == nil)
        assert(!model.setVolume(0.5, token: oldDrag) && mock.writes.isEmpty)

        mock.acceptSwitch = false
        choose(model, a.uid)
        assert(model.state.defaultUID == b.uid && !model.state.switchPending && model.state.writeFailed)
        mock.acceptSwitch = true
        choose(model, a.uid)
        mock.reading = headset
        mock.topologyEpoch += 1
        mock.publish()
        assert(model.state.defaultUID == c.uid && !model.state.switchPending && model.state.writeFailed)
        assert(model.state.volume == nil && model.state.muted == true && model.state.token != nil)
        assert(mock.switchAttempts == [b.uid, a.uid, a.uid], "An external selection is never countermanded.")

        choose(model, b.uid)
        mock.inventory = SystemOutputInventory(options: options.filter { $0.uid != b.uid }, canSetDefault: true)
        mock.topologyEpoch += 1
        mock.publish()
        assert(!model.state.switchPending && model.state.writeFailed && model.state.defaultUID == c.uid)

        mock.inventory = SystemOutputInventory(options: options, canSetDefault: true)
        mock.publish()
        mock.inventory = SystemOutputInventory(options: options.filter { $0.uid != b.uid }, canSetDefault: true)
        choose(model, b.uid)
        assert(model.state.writeFailed && model.state.defaultUID == c.uid, "Re-resolve a row that vanished after the menu was drawn.")
        model.stop()

        let timed = SystemOutputModel(backend: mock, confirmationTimeout: .zero)
        timed.start()
        choose(timed, a.uid)
        assert(timed.state.switchPending && timed.state.defaultUID == c.uid)
        await waitForTransition("output selection timeout") { !timed.state.switchPending }
        assert(!timed.state.switchPending && timed.state.writeFailed && timed.state.defaultUID == c.uid)
        let attempts = mock.switchAttempts.count
        mock.reading = speaker
        mock.topologyEpoch += 1
        mock.publish()
        assert(timed.state.defaultUID == a.uid && !timed.state.writeFailed && mock.switchAttempts.count == attempts,
               "A late HAL update can be reported without retry or rollback.")
        mock.inventory = SystemOutputInventory(options: options, canSetDefault: false)
        mock.publish()
        assert(!timed.state.canSelectOutput && timed.state.volume == 0.25)
        choose(timed, c.uid)
        assert(mock.switchAttempts.count == attempts, "A read-only selector does not disable the existing hardware controls or write a default.")
        mock.inventory = SystemOutputInventory(options: options, canSetDefault: true)
        mock.publish()
        mock.reading = display
        choose(timed, c.uid)
        assert(timed.state.defaultUID == b.uid && mock.switchAttempts.count == attempts,
               "An external switch detected before the setter must win.")
        mock.afterSwitchWrite = { mock.reading = headset; mock.topologyEpoch += 1 }
        choose(timed, c.uid)
        assert(timed.state.defaultUID == c.uid && !timed.state.switchPending && timed.state.muted == true,
               "An immediate matching readback can confirm the request without waiting for another event.")
        timed.stop()
        print("PASS: system selector confirmation, fixed-level outputs, stale drag, failure, hot unplug, external change, timeout and no-op")
    }

}
