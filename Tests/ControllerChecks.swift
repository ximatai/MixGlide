import Foundation
import CoreAudio
import Synchronization

private final class FailingRoutes: AudioRouteBackend {
    let attempts = Mutex<[AudioObjectID: Int]>([:])
    func devices() -> [OutputDevice] { [OutputDevice(id: 9, uid: "test", name: "Mock")] }
    func defaultOutput() -> AudioObjectID { 9 }
    func fingerprint(_ output: OutputDevice) -> [UInt64] { [0] }
    func apps(cache: inout [AudioObjectID: CachedProcessOwner], liveObjects: inout Set<AudioObjectID>) -> [AudioApp] {
        liveObjects = [1, 2]
        return liveObjects.map { AudioApp(id: String($0), name: String($0), processes: [$0], active: true, sourceDevices: [9]) }
    }
    func openApplicationTap(processes: [AudioObjectID]) throws -> any ApplicationAudioSession {
        attempts.withLock { $0[processes[0], default: 0] += 1 }
        throw HALFailure(operation: "Simulated tap failure", code: -1)
    }
}

func checkControllerRecovery() async {
    let intent = RouteRevision()
    let backend = FailingRoutes()
    let controller = AudioController(intent: intent, backend: backend)
    var prefs = ["1": Preference(volume: 35, name: "One"), "2": Preference(volume: 20, name: "Two")]
    await controller.update(preferences: prefs, enabled: true, revision: intent.advance(), scan: true)
    precondition(backend.attempts.withLock { $0 } == [1: 1, 2: 1])
    prefs["1"]?.volume = 56
    await controller.update(preferences: prefs, enabled: true, revision: intent.advance(), scan: false)
    precondition(backend.attempts.withLock { $0 } == [1: 1, 2: 1])
    await controller.update(preferences: prefs, enabled: true, revision: intent.advance(), scan: true, retry: .apps(["1"]))
    precondition(backend.attempts.withLock { $0 } == [1: 2, 2: 1])
    let stale = intent.advance()
    let latest = intent.advance()
    await controller.update(preferences: prefs, enabled: true, revision: stale, scan: true, retry: .apps(["2"]))
    await controller.update(preferences: prefs, enabled: true, revision: latest, scan: false)
    precondition(backend.attempts.withLock { $0 } == [1: 2, 2: 2])
    await controller.update(preferences: prefs, enabled: true, revision: intent.advance(), scan: true, retry: .all)
    precondition(backend.attempts.withLock { $0 } == [1: 3, 2: 3])
    let removed = prefs.removeValue(forKey: "1")
    await controller.update(preferences: prefs, enabled: true, revision: intent.advance(), scan: false)
    prefs["1"] = removed
    await controller.update(preferences: prefs, enabled: true, revision: intent.advance(), scan: false)
    precondition(backend.attempts.withLock { $0 } == [1: 4, 2: 3])
    for missing in ["missing-A", "missing-B", "missing-B"] {
        prefs["1"]?.outputUID = missing
        await controller.update(preferences: prefs, enabled: true, revision: intent.advance(), scan: false)
    }
    precondition(backend.attempts.withLock { $0 } == [1: 6, 2: 3])
    print("PASS: reset clears only its own attempt, different missing UIDs retry once each")
    await controller.shutdown()

    var work = PendingRouteWork()
    work.enqueue(scan: true, retry: .apps(["1"]))
    work.enqueue(scan: false, retry: .apps(["2"]))
    precondition(work.retry == .apps(["1", "2"]))
    work.enqueue(scan: true, retry: .all)
    work.enqueue(scan: true, retry: .apps(["1"]))
    precondition(work.retry == .all)
    print("PASS: AudioController isolated retry, superseded request, slider, merged scope and global retry")
}

func checkMixerStore() {
    let domain = "local.appmixer.tests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: domain)!
    defer { defaults.removePersistentDomain(forName: domain) }
    let store = MixerPreferencesStore(defaults: defaults)
    precondition(store.appearance == MixerAppearance() && store.appearance.layout == .capsule)
    let classic = MixerAppearance(layout: .classic, palette: .dark, showPercent: false)
    store.appearance = classic
    precondition(MixerPreferencesStore(defaults: defaults).appearance == classic)
    defaults.set(["layout": "future", "palette": "light"], forKey: "AppMixer.Appearance.v1")
    precondition(store.appearance == MixerAppearance(layout: .capsule, palette: .light, showPercent: true))
    var state = SoftwareOutputState(uid: "A")
    state.phase = .active
    state.volume = 0.36
    state.muted = true
    store.softwareVolumes = ["A": SoftwareVolumePreference(state)!]
    let saved = MixerPreferencesStore(defaults: defaults).softwareVolumes
    precondition(saved["B"] == nil && saved["A"]?.resume == true)
    let next = SoftwareOutputState(uid: "A", preference: saved["A"])
    precondition(next.phase == .checking && next.volume == 0.36 && next.muted)
    defaults.set(Data(#"{"A":{"volume":1.5,"muted":false,"resume":true}}"#.utf8), forKey: "AppMixer.SoftwareVolume.v1")
    precondition(store.softwareVolumes.isEmpty)
    print("PASS: device-specific software volume and mute reload only into verification, invalid level rejected")
    var drag = CapsuleAdjustment(volume: 35)
    precondition(drag.move(to: 0, width: 400) == 35)
    precondition(drag.move(to: 40, width: 400) == 45)
    precondition(drag.move(to: 400, width: 400) == 100)
    precondition(drag.move(to: 396, width: 400) == 99)
    precondition(drag.move(to: -400, width: 400) == 0)
    precondition(drag.move(to: -396, width: 400) == 1)
    precondition(drag.move(to: .nan, width: 0) == 1)
    print("PASS: independent layout, palette, percentages, fallback and relative capsule drag")
    precondition(!store.enabled)
    store.enabled = true
    store.saveRoutes(["1": Preference(volume: -5, name: "One"), "2": Preference(name: "Two")])
    precondition(store.enabled && store.routes() == ["1": Preference(volume: 0, name: "One")])
    let key = "AppMixer.PinnedApplications.v1"
    let order = "AppMixer.PinnedOrder.v1"
    defaults.set(Data(#"{"1":{"name":"One","path":"/legacy"}}"#.utf8), forKey: key)
    defaults.set(["2", "1", "1"], forKey: order)
    precondition(store.loadPins().order.ids == ["1"])
    precondition(defaults.stringArray(forKey: order) == ["1"])
    precondition(!String(decoding: defaults.data(forKey: key)!, as: UTF8.self).contains("legacy"))
    defaults.set(Data([0]), forKey: key)
    precondition(store.loadPins().pins.isEmpty && defaults.stringArray(forKey: order) == ["1"])
    print("PASS: isolated mixer preferences, v1 normalization and pin migration")
}

private final class TestHardware: AudioRouteBackend {
    let defaultID = Mutex<AudioObjectID>(9)
    let discoveryFails = Mutex(false)
    let closes = Mutex(0)
    let sameName = Mutex(false)
    let includeIdle = Mutex(false)
    let omitPlayer = Mutex(false)
    let unresolvedPlayer = Mutex(false)
    let includeHelper = Mutex(false)
    let includeBridge = Mutex(false)
    let opened = Mutex<[[AudioObjectID]]>([])
    let layout = Mutex<UInt64>(1)
    let switchDefaultOnStart = Mutex(false)
    let changeFormatOnStart = Mutex(false)
    let activated = Mutex<[AudioObjectID]>([])
    let target = Mutex<AudioObjectID?>(10)
    let starts = Mutex<[AudioObjectID]>([])
    let holds = Mutex(0)
    let clock = Mutex(ContinuousClock.now)
    func devices() -> [OutputDevice] {
        var devices = [OutputDevice(id: 9, uid: "speakers", name: "Speakers")]
        if includeBridge.withLock({ $0 }) {
            devices.append(OutputDevice(id: 105, uid: "MiRemoteV2ch_UID", name: "MiRemoteV 2ch", profile: .inputStreams))
        }
        if let id = target.withLock({ $0 }) {
            devices.append(OutputDevice(id: id, uid: "headphones", name: sameName.withLock { $0 } ? "Speakers" : "Headphones"))
        }
        return devices
    }
    func defaultOutput() -> AudioObjectID { defaultID.withLock { $0 } }
    func fingerprint(_ output: OutputDevice) -> [UInt64] { [0, layout.withLock { $0 }] }
    func apps(cache: inout [AudioObjectID: CachedProcessOwner], liveObjects: inout Set<AudioObjectID>) throws -> [AudioApp] {
        if discoveryFails.withLock({ $0 }) { throw HALFailure(operation: "Missing inventory", code: -1) }
        liveObjects = []
        var result: [AudioApp] = []
        if !omitPlayer.withLock({ $0 }) {
            liveObjects.insert(1)
            var processes: [AudioObjectID] = unresolvedPlayer.withLock { $0 } ? [] : [1]
            if includeHelper.withLock({ $0 }) {
                liveObjects.insert(3)
                processes.append(3)
            }
            if !processes.isEmpty {
                result.append(AudioApp(id: "1", name: "One", processes: processes, active: true, sourceDevices: [9]))
            }
        }
        if includeBridge.withLock({ $0 }) {
            liveObjects.insert(165)
            result.append(AudioApp(id: "com.hd838a.RemoteMic", name: "无线麦", processes: [165], active: true, sourceDevices: [105]))
        }
        if includeIdle.withLock({ $0 }) {
            liveObjects.insert(2)
            result.append(AudioApp(id: "2", name: "Idle", processes: [2], active: false, sourceDevices: [9]))
        }
        return result
    }
    func openApplicationTap(processes: [AudioObjectID]) -> any ApplicationAudioSession {
        opened.withLock { $0.append(processes) }
        return StalledSession(hardware: self, processes: processes)
    }
}

private final class StalledSession: ApplicationAudioSession {
    let hardware: TestHardware
    var processes: [AudioObjectID]
    var outputID: AudioObjectID = 0
    var outputUID: String?
    var sourceMuteRequested = true
    var renderedFrames: UInt64 { 0 }
    var cleanupError: HALFailure? { nil }

    init(hardware: TestHardware, processes: [AudioObjectID]) {
        self.hardware = hardware
        self.processes = processes
    }
    func updateProcesses(_ ids: [AudioObjectID]) { processes = ids }
    func requestSourceMute() { sourceMuteRequested = true }
    func start(output: OutputDevice) {
        outputID = output.id
        outputUID = output.uid
        hardware.starts.withLock { $0.append(output.id) }
        if hardware.switchDefaultOnStart.withLock({ $0 }) { hardware.defaultID.withLock { $0 = 10 } }
        if hardware.changeFormatOnStart.withLock({ $0 }) { hardware.layout.withLock { $0 += 1 } }
    }
    func hold() {
        outputID = 0
        outputUID = nil
        hardware.holds.withLock { $0 += 1 }
    }
    func setGain(_ gain: Float) {
        if gain > 0 { hardware.activated.withLock { $0.append(outputID) } }
    }
    func silenceOutput() {}
    func close() -> Bool { hardware.closes.withLock { $0 += 1 }; return true }
    func setMetering(_ enabled: Bool) {}
    func takeInputPeak() -> Float? { nil }
}

func checkDeviceRecovery() async {
    let intent = RouteRevision()
    let hardware = TestHardware()
    let controller = AudioController(intent: intent, backend: hardware, now: { hardware.clock.withLock { $0 } })
    let prefs = ["1": Preference(outputUID: "headphones", name: "One")]
    let revision = intent.advance()
    func scan() async {
        await controller.update(preferences: prefs, enabled: true, revision: revision, scan: true)
    }
    await scan()
    hardware.target.withLock { $0 = nil }
    await scan()
    precondition(hardware.starts.withLock { $0 } == [10] && hardware.holds.withLock { $0 } == 1)
    hardware.target.withLock { $0 = 11 }
    await scan()
    precondition(hardware.starts.withLock { $0 } == [10, 11])
    for _ in 0..<3 {
        hardware.clock.withLock { $0 += .seconds(5) }
        await scan()
    }
    precondition(hardware.starts.withLock { $0 } == [10, 11, 11])
    precondition(hardware.holds.withLock { $0 } == 3)
    await controller.shutdown()
    print("PASS: explicit UID disconnect, no speaker fallback, new device ID, one stalled-render recovery then hold")
}

func checkScanCadenceAndObservations() {
    for flags in 0..<16 {
        let cadence = ScanCadence.select(visible: flags & 1 != 0, processing: flags & 2 != 0,
                                         softwareOutput: flags & 4 != 0, settled: flags & 8 == 0)
        precondition(cadence == (flags == 0 ? .idle : .responsive))
    }
    let warning = RouteNotice("mute unconfirmed",
                              display: .failure(revision: 2, selectedOutputUID: "old", evidence: .confirmedRoute),
                              safetyEvidence: .originalPlaybackMayContinue)
    var state = RouteObservations(notices: ["A": RouteNotice("rendered"), "B": warning], rendering: ["A", "C"])
    state.switchingOutput(for: "A")
    precondition(state.rendering == ["C"] && state.notices["A"]?.display == .transition)
    state.switchingOutput(for: "B")
    precondition(state.notices["B"] == warning)
    let issue = state.issue(for: "B", revision: 3, appliedRevision: 2, enabled: false,
                            controllable: true, customized: true, unavailable: true, blocked: true)
    precondition(issue == .safetyWarning(detail: "mute unconfirmed"))
    precondition(state.issue(for: "A", revision: 3, appliedRevision: 2, enabled: true,
                             controllable: true, customized: true, unavailable: true, blocked: false) == nil)
    let beforeFailure = state
    state.inventoryUnavailable(for: ["A", "B", "C"])
    precondition(beforeFailure.notices["B"] == warning)
    precondition(state.rendering.isEmpty && state.notices["C"]?.display == .inventoryUnknown)
    precondition(state.issue(for: "B", revision: 4, appliedRevision: 4, enabled: true,
                             controllable: true, customized: true, unavailable: false, blocked: true) == issue)
    print("PASS: 16 scan conditions, output transition, isolated rendering and retained safety evidence")
}

private func checkUnresolvedPlayer() async {
    for uid: String? in [nil, "headphones"] {
        let hardware = TestHardware()
        let intent = RouteRevision()
        let controller = AudioController(intent: intent, backend: hardware)
        let prefs = ["1": Preference(muted: true, outputUID: uid, name: "One")]
        func scan() async {
            await controller.update(preferences: prefs, enabled: true, revision: intent.advance(), scan: true)
        }
        await scan()
        hardware.unresolvedPlayer.withLock { $0 = true }
        await scan()
        precondition(hardware.holds.withLock { $0 == 1 } && hardware.closes.withLock { $0 == 0 })
        // A visible helper cannot prove the old process exited either.
        hardware.includeHelper.withLock { $0 = true }
        await scan()
        precondition(hardware.holds.withLock { $0 == 2 } && hardware.starts.withLock { $0.count == 1 })
        hardware.unresolvedPlayer.withLock { $0 = false }
        await scan()
        precondition(hardware.opened.withLock { $0 == [[1]] } && hardware.starts.withLock { $0.count == 2 })
        hardware.omitPlayer.withLock { $0 = true }
        await scan()
        precondition(hardware.closes.withLock { $0 == 1 })
        await controller.shutdown()
    }
    print("PASS: follow and explicit mute survive missing identity and partial membership, reuse on recovery and release on exit")
}

private func checkDiscoveryAndMeterRecovery() async {
    let intent = RouteRevision()
    let hardware = TestHardware()
    let attempts = Mutex(0)
    let controller = AudioController(intent: intent, backend: hardware, makeMonitor: { _ in
        attempts.withLock { $0 += 1 }
        throw HALFailure(operation: "Simulated monitor failure", code: -1)
    })
    func update(_ volume: Double, scan: Bool, enabled: Bool = true) async {
        let prefs = volume == 100 ? [:] : ["1": Preference(volume: volume, name: "One")]
        await controller.update(preferences: prefs, enabled: enabled, revision: intent.advance(), scan: scan)
    }
    await update(40, scan: true)
    hardware.discoveryFails.withLock { $0 = true }
    await update(40, scan: true)
    await update(25, scan: false)
    precondition(hardware.holds.withLock { $0 > 0 } && hardware.closes.withLock { $0 == 0 })
    hardware.discoveryFails.withLock { $0 = false }
    await update(25, scan: true)
    precondition(hardware.activated.withLock { $0 == [9, 9] } && hardware.closes.withLock { $0 == 0 })
    hardware.discoveryFails.withLock { $0 = true }
    await update(25, scan: true)
    await update(100, scan: false)
    precondition(hardware.closes.withLock { $0 == 1 })
    hardware.discoveryFails.withLock { $0 = false }
    await update(25, scan: true)
    hardware.discoveryFails.withLock { $0 = true }
    await update(25, scan: true)
    await update(25, scan: false, enabled: false)
    precondition(hardware.closes.withLock { $0 == 2 })
    hardware.discoveryFails.withLock { $0 = false }
    await update(100, scan: true)
    await controller.setMetersRequested(true, generation: 1)
    await update(100, scan: true)
    precondition(attempts.withLock { $0 == 1 })
    await controller.setMetersRequested(true, generation: 3)
    await controller.setMetersRequested(false, generation: 2)
    await update(100, scan: true)
    precondition(attempts.withLock { $0 == 2 })
    await controller.update(preferences: [:], enabled: true, revision: intent.advance(), scan: false, ignored: ["1"])
    await controller.setMetersRequested(true, generation: 4)
    precondition(attempts.withLock { $0 == 2 })
    await update(100, scan: false)
    precondition(attempts.withLock { $0 == 3 })
    await controller.setMetersRequested(false, generation: 5)
    let explicit = ["1": Preference(volume: 44, outputUID: "headphones", name: "One")]
    await controller.update(preferences: explicit, enabled: true, revision: intent.advance(), scan: true)
    let closes = hardware.closes.withLock { $0 }
    hardware.discoveryFails.withLock { $0 = true }
    await controller.update(preferences: explicit, enabled: true, revision: intent.advance(), scan: false, ignored: ["1"])
    precondition(hardware.closes.withLock { $0 == closes + 1 })
    print("PASS: ignored source skips monitoring and releases an explicit route even on scan failure")
    await controller.shutdown()
    print("PASS: failed discovery holds source mute across edits, reset/pause close, rapid reopen retries monitoring")
}

func checkRouteActivation() async {
    await checkUnresolvedPlayer()
    await checkDiscoveryAndMeterRecovery()
    let intent = RouteRevision()
    let hardware = TestHardware()
    let controller = AudioController(intent: intent, backend: hardware, now: { hardware.clock.withLock { $0 } })
    let revision = intent.advance()
    let preferences = ["1": Preference(volume: 40, name: "One")]
    func scan() async {
        await controller.update(preferences: preferences, enabled: true, revision: revision, scan: true)
    }
    hardware.switchDefaultOnStart.withLock { $0 = true }
    await scan()
    precondition(hardware.starts.withLock { $0 } == [9] && hardware.activated.withLock { $0.isEmpty })
    hardware.switchDefaultOnStart.withLock { $0 = false }
    await scan()
    precondition(hardware.activated.withLock { $0 } == [10])

    hardware.changeFormatOnStart.withLock { $0 = true }
    hardware.clock.withLock { $0 += .seconds(5) }
    await scan()
    // Existing route receives one gain update before the stall check. The
    // replacement session with the mutated format must never receive gain.
    precondition(hardware.starts.withLock { $0 } == [9, 10, 10])
    precondition(hardware.activated.withLock { $0 } == [10, 10])
    hardware.changeFormatOnStart.withLock { $0 = false }
    await scan()
    precondition(hardware.activated.withLock { $0 } == [10, 10, 10])

    for _ in 0..<50 {
        await controller.setSleeping(true)
        await controller.setSleeping(false)
    }
    precondition(hardware.activated.withLock { $0.count == 53 && $0.allSatisfy { $0 == 10 } })
    hardware.defaultID.withLock { $0 = 9 }
    await controller.update(preferences: ["1": Preference(volume: 90, name: "One")],
                            enabled: true, revision: intent.advance(), scan: false)
    precondition(hardware.activated.withLock { $0.count == 53 })
    await controller.update(preferences: preferences, enabled: true, revision: intent.advance(), scan: true)
    precondition(hardware.activated.withLock { $0.count == 54 && $0.last == 9 })
    print("PASS: stale default gain edit held until the next scan")
    await controller.shutdown()
    print("PASS: silent stale default, format change on watchdog restart, 50 simulated sleep/wake cycles")
}

@MainActor func checkMixerExperience() async {
    let suite = "local.appmixer.experience." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MixerPreferencesStore(defaults: defaults)
    let hardware = TestHardware()
    hardware.sameName.withLock { $0 = true }
    let model = MixerModel(store: store, backend: hardware)
    func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<200 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        preconditionFailure("Timed out waiting for mixer snapshot")
    }
    await waitFor { model.outputInventoryKnown && model.apps.count == 1 }
    let app = model.apps[0], speaker = model.devices[0], headphones = model.devices[1]
    precondition(speaker.name == headphones.name && headphones.uid != speaker.uid)
    precondition(speaker.menuName(in: model.devices) != headphones.menuName(in: model.devices))
    precondition(speaker.menuName(in: [speaker]) == speaker.name)
    precondition(model.showIntroduction && !model.enabled && !model.remembersVolume(for: app))
    model.dismissIntroduction()
    model.toggleMemory(for: app)
    model.setVolume(for: app, to: 75)
    precondition(!model.needsConsent && !store.showIntroduction && !store.enabled)
    precondition(model.rowState(for: app, issue: nil) == .saved)
    model.toggleMute(for: app)
    model.selectOutput(headphones, for: app)
    model.setVolume(for: app, to: 25)
    model.selectOutput(speaker, for: app)
    precondition(model.preference(app).volume == 25 && model.preference(app).muted)
    await waitFor { model.recallOption(for: app)?.volume == 75 }
    model.recall(headphones, volume: 75, for: app)
    precondition(model.preference(app).volume == 25)
    model.recall(speaker, volume: 75, for: app)
    precondition(model.preference(app).volume == 75 && model.preference(app).muted)
    model.selectOutput(headphones, for: app)
    precondition(model.preference(app).volume == 25 && model.preference(app).muted)
    model.selectOutput(nil, for: app)
    hardware.defaultID.withLock { $0 = 10 }
    model.setVolume(for: app, to: 46)
    model.setScenesVisible(true)
    await waitFor { model.defaultID == 10 }
    precondition(model.preference(app).volume == 46 && model.preference(app).outputUID == nil)
    await model.shutdown()
    let saved = store.deviceVolumes()
    precondition(saved.volume(app.id, uid: speaker.uid) == 75 && saved.volume(app.id, uid: headphones.uid) == 25)
    precondition(saved.volume("other", uid: speaker.uid) == nil && saved.volume(app.id, uid: "other") == nil)
    let reopened = MixerModel(store: store, backend: hardware)
    await waitFor { reopened.outputInventoryKnown }
    precondition(!reopened.showIntroduction && reopened.remembersVolume(for: app))
    reopened.toggleMemory(for: app)
    await reopened.shutdown()
    precondition(store.deviceVolumes().entries.isEmpty && hardware.starts.withLock { $0.isEmpty })
    // An inactive routed application has an informational detail. Each wheel tick on
    // the first app must leave the second row intact before AND after publication.
    let pair = TestHardware()
    pair.includeIdle.withLock { $0 = true }
    store.enabled = true
    store.saveRoutes(["2": Preference(volume: 71, outputUID: "speakers", name: "Idle")])
    store.savePins(["2": PinnedApplication(name: "Idle")])
    let mixer = MixerModel(store: store, backend: pair)
    await waitFor { mixer.outputInventoryKnown && mixer.apps.count == 2 && mixer.canRetryCurrentRowIssue }
    let first = mixer.apps.first { $0.id == "1" }!
    let idle = mixer.apps.first { $0.id == "2" }!
    let info = mixer.rowIssue(for: idle)
    guard case .status = info else { preconditionFailure("Expected an idle source detail: \(String(describing: info))") }
    let token = mixer.beginVolumeGesture(for: first)!
    var dropped = 0
    for tick in 1...12 {
        mixer.setVolume(for: first, to: Double(100 - tick * 2), gesture: token)
        if mixer.rowIssue(for: idle) != info { dropped += 1 }
        await waitFor { mixer.canRetryCurrentRowIssue }
        precondition(mixer.rowIssue(for: idle) == info)
    }
    mixer.endVolumeGesture(token)
    print("Unrelated row transient detail drops: \(dropped)/12")
    precondition(dropped == 0)
    mixer.setVolume(for: first, to: 64)
    mixer.setVolume(for: first, to: 62)
    precondition(mixer.rowIssue(for: idle) == info)
    mixer.retryAll()
    mixer.setVolume(for: first, to: 60)
    precondition(mixer.rowIssue(for: idle) == nil)
    await waitFor { mixer.canRetryCurrentRowIssue }
    precondition(mixer.rowIssue(for: idle) == info)
    mixer.selectOutput(nil, for: idle)
    mixer.setVolume(for: first, to: 50)
    precondition(mixer.rowIssue(for: idle) == nil)
    await mixer.shutdown()
    print("PASS: unrelated wheel ticks keep idle detail, pending output switch invalidates it")
    let micID = "com.hd838a.RemoteMic"
    let legacy = [micID: Preference(volume: 52, name: "无线麦")]
    let pins = [micID: PinnedApplication(name: "无线麦")]
    store.saveRoutes(legacy)
    store.savePins(pins)
    let other = AudioApp(id: "other", name: "无线麦", processes: [3], active: true, sourceDevices: [9])
    var visibility = PanelAppVisibility()
    precondition(visibility.rows([other], pinned: pins, policy: .init(), now: .now,
                                 needsAttention: { _ in false }, isRunning: { _ in true }) == [other])
    let bridge = TestHardware()
    bridge.includeBridge.withLock { $0 = true }
    let protectedMixer = MixerModel(store: store, backend: bridge)
    await waitFor { protectedMixer.outputInventoryKnown && protectedMixer.canRetryCurrentRowIssue }
    precondition(protectedMixer.apps.map(\.id) == ["1"])
    precondition(!protectedMixer.devices.contains { $0.uid == "MiRemoteV2ch_UID" })
    protectedMixer.setVolume(for: protectedMixer.apps[0], to: 62)
    await waitFor { protectedMixer.canRetryCurrentRowIssue && bridge.starts.withLock { !$0.isEmpty } }
    precondition(bridge.opened.withLock { $0 == [[1]] })
    let one = protectedMixer.apps[0]
    protectedMixer.togglePinned(one)
    protectedMixer.ignore(one)
    await waitFor { protectedMixer.canRetryCurrentRowIssue && bridge.closes.withLock { $0 == 1 } }
    protectedMixer.setVolume(for: one, to: 90)
    precondition(protectedMixer.apps.isEmpty && protectedMixer.sceneCandidates.isEmpty)
    precondition(protectedMixer.preference(one).volume == 62)
    await protectedMixer.shutdown()
    let restored = MixerModel(store: store, backend: bridge)
    await waitFor { restored.outputInventoryKnown && restored.canRetryCurrentRowIssue }
    precondition(restored.apps.isEmpty && restored.ignoredApps == ["1": "One"])
    precondition(bridge.opened.withLock { $0 == [[1]] })
    restored.restoreIgnoredApp("1")
    await waitFor { restored.canRetryCurrentRowIssue && restored.apps.count == 1 }
    precondition(restored.isPinned(one) && restored.preference(one).volume == 62)
    precondition(store.ignoredApps.isEmpty && bridge.opened.withLock { $0 == [[1], [1]] })
    bridge.discoveryFails.withLock { $0 = true }
    restored.retryAll()
    await waitFor { restored.globalError != nil }
    precondition(restored.apps.map(\.id) == ["1"] && restored.apps[0].processes.isEmpty)
    bridge.omitPlayer.withLock { $0 = true }
    bridge.discoveryFails.withLock { $0 = false }
    restored.retryAll()
    await waitFor { restored.globalError == nil && restored.apps.isEmpty }
    precondition(restored.isPinned(one) && restored.preference(one).volume == 62)
    bridge.omitPlayer.withLock { $0 = false }
    restored.retryAll()
    await waitFor { restored.apps.map(\.id) == ["1"] }
    precondition(restored.isPinned(one) && restored.preference(one).volume == 62)
    print("PASS: failed scan keeps identity, confirmed exit hides pin, relaunch keeps volume and pin")
    await restored.shutdown()
    var policy = AudioManagementPolicy()
    var mixed = other
    mixed.sourceDevices = [9, 105]
    policy.observe([mixed], devices: bridge.devices())
    precondition(policy.excludes(mixed.id))
    policy.observe([other], devices: bridge.devices())
    precondition(!policy.excludes(other.id))
    print("PASS: ignore survives restart, skips scenes and stale edits, restore keeps pin and volume, mixed bridge protected")
    print("PASS: RemoteMic bridge excluded despite old pin and 52% volume, only normal playback tapped")
    store.enabled = false
    precondition(!store.showIntroduction)
    let malformed = DeviceVolumeMemory(["app": ["": 1, "tooLoud": 101, "bad": .nan, "valid": 12]])
    precondition(malformed.entries["app"] == ["valid": 12])
    func state(_ issue: MixerRowIssue? = nil, current: Bool = true, rendering: Bool = true,
               online: Bool = true, muted: Bool = false, zero: Bool = false,
               evidence: RouteNotice.SafetyEvidence? = nil) -> MixerRowState {
        .resolve(issue: issue, customized: true, enabled: true, current: current,
                 blocked: false, rendering: rendering, muted: muted, online: online, zeroVolume: zero, safetyEvidence: evidence)
    }
    precondition(state() == .processing && state(muted: true) == .muted)
    precondition(state(current: false) == .updating && state(rendering: false, online: false) == .waiting)
    precondition(state(.safetyWarning(detail: "failure")) == .attention)
    precondition(state(zero: true) == .zeroVolume && state(muted: true, zero: true) == .muted)
    precondition(state(current: false, zero: true) == .updating)
    precondition(state(.safetyWarning(detail: "hold"), zero: true, evidence: .sourceMuteRequested) == .paused)
    precondition(state(.safetyWarning(detail: "risk"), evidence: .originalPlaybackMayContinue) == .attention)
    precondition(state(.outputUnavailable) == .unavailable)
    print("PASS: real mixer with simulated devices, onboarding, opt-in, quieter recall, explicit increase, mute, restart and forget")
}
