import Foundation
import Combine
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

private func checkSpectrum() {
    for rate in [44100.0, 48000.0, 96000.0, 192000.0] {
        let n = SpectrumWindow.size(for: rate)
        let plan = SpectrumPlan(size: n)!
        let zero = [Float](repeating: 0, count: n)
        func tone(_ hz: Double) -> [Float] {
            (0..<n).map { Float(0.5 * sin(2 * Double.pi * hz * Double($0) / rate)) }
        }
        func bands(_ l: [Float], _ r: [Float]) -> [Float] {
            plan.levels(SpectrumWindow(rate: rate, left: l, right: r))!
        }
        precondition(bands(zero, zero).allSatisfy { $0 == 0 })
        for (hz, range) in [(110.0, 6...11), (1000, 29...33), (8000, 50...55)] {
            let input = tone(hz)
            let values = bands(input, input.map { -$0 })
            let best = values.firstIndex(of: values.max()!)!
            precondition(range.contains(best) && values[best] > 0.8)
            precondition(bands(zero, input)[best] > 0.75)
            precondition(values.count == 60 && values.allSatisfy { (0...1).contains($0) })
        }
        let sample = SpectrumWindow(rate: rate, left: tone(110), right: tone(8000))
        let start = ContinuousClock.now
        var checksum: Float = 0
        for _ in 0..<1000 { checksum += plan.levels(sample)!.max()! }
        precondition(checksum > 700)
        print("PASS: stereo FFT, silence, polarity, low/mid/high at", rate, "Hz. 1000 windows:", start.duration(to: .now))
    }
    for style in MixerAppearance.MeterStyle.allCases {
        for index in [0, 30, 59] {
            var bands = [Float](repeating: 0, count: SpectrumLayout.bandCount)
            bands[index] = 1
            let targets = style.regions(bands)
            precondition(targets.count == style.regionCount)
            let center = index * targets.count / bands.count
            precondition(targets.firstIndex(of: targets.max()!) == center)
            if style == .waveform {
                precondition(targets == bands)
            } else {
                precondition(targets[center] > 0.2 && targets[center] < 0.55)
                precondition(targets[center == 0 ? 1 : center - 1] > 0)
            }
        }
    }
    let timings: [(MixerAppearance.MeterStyle, Double, Double)] = [
        (.gradient, 0.16, 0.50), (.outline, 0.19, 0.58), (.glow, 0.25, 0.75)
    ]
    for (style, attack, release) in timings {
        let loud = style.regions(Array(repeating: 1, count: SpectrumLayout.bandCount))
        precondition(loud.allSatisfy { abs($0 - 0.9) < 0.0001 })
        let quiet = style.regions(Array(repeating: 0.2, count: SpectrumLayout.bandCount))
        precondition(quiet.allSatisfy { abs($0 - 0.244) < 0.0001 })
        // A quiet narrow note must register within a quarter second without flashing on the first frame.
        var note = [Float](repeating: 0, count: SpectrumLayout.bandCount)
        note[31] = 0.28
        let targets = style.regions(note)
        var pulse = MeterLights(style: style)
        pulse.update(targets, elapsed: 1.0 / 30)
        let center = style.regionCount / 2
        precondition(pulse.columns[center].height < 0.065)
        pulse.update(targets, elapsed: 0.25 - 1.0 / 30)
        precondition(pulse.columns[center].height > 0.06)
        var effect = MeterLights(style: style)
        var subdivided = effect
        precondition(effect.update(loud, elapsed: attack))
        for _ in 0..<10 { subdivided.update(loud, elapsed: attack / 10) }
        precondition(abs(effect.columns[0].height - 0.81) < 0.0001)
        precondition(abs(effect.columns[0].height - subdivided.columns[0].height) < 0.0001)
        precondition(effect.update([], elapsed: release))
        precondition(abs(effect.columns[0].height - 0.081) < 0.0001)
        for _ in 0..<60 { effect.update([], elapsed: 1.0 / 30) }
        precondition(!effect.update([], elapsed: 0))
        precondition(effect.columns.allSatisfy { $0.height == 0 && $0.cap == 0 })
    }
    print("PASS: ambient meter grouping, peak compression, attack, release and idle settling")
    var glow = MeterLights(style: .glow)
    precondition(glow.update([1, 0, 0], elapsed: 0.033))
    precondition(glow.columns[0].height < 0.3)
    precondition(!glow.update([1, 0, 0], elapsed: 0.2, reduceMotion: true))
    precondition(glow.update([], elapsed: 0.3) && glow.columns[0].cap == glow.columns[0].height)
    var classic = MeterLights(style: nil)
    classic.update([1], elapsed: 0.033)
    classic.update([], elapsed: 0.12)
    precondition(classic.columns.count == 1 && classic.columns[0].cap == 1 && classic.columns[0].height < 1)
    print("PASS: capsule low/mid/high grouping, glow response, silence and classic peak hold")
    var lights = MeterLights()
    lights.update([1, 0, .nan], elapsed: 0.030)
    precondition(lights.columns[0].height == 1 && lights.columns[1].height == 0 && lights.columns[2].height == 0)
    lights.update([], elapsed: 0.18)
    precondition(lights.columns[0].cap == 1 && lights.columns[0].height < 0.3)
    var slower = lights
    lights.update([], elapsed: 0.05)
    lights.update([], elapsed: 0.05)
    slower.update([], elapsed: 0.10)
    precondition(abs(lights.columns[0].cap - slower.columns[0].cap) < 0.0001)
    precondition(lights.columns[0].height == 0 && lights.columns[0].cap < 1)
    precondition(!lights.update([], elapsed: 0.4))
    precondition(!lights.update([0.5], elapsed: 0, reduceMotion: true) && lights.columns[0].cap == 0.5)
    print("PASS: timed attack, release, hold, gravity, reduced motion and refresh independence")
}

func checkMixerStore() {
    let domain = "local.mixglide.tests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: domain)!
    defer { defaults.removePersistentDomain(forName: domain) }
    let store = MixerPreferencesStore(defaults: defaults)
    precondition(store.appearance == MixerAppearance() && store.appearance.layout == .capsule)
    precondition(store.appearance.themeColor == .system && ThemeColor.system.controlTint == nil)
    for color in ThemeColor.allCases {
        for ramp in [color.ramp(in: .light), color.ramp(in: .dark)] {
            precondition((ramp.overrideColor == nil) == (color == .system))
        }
    }
    defaults.set(["themeColor": "blueViolet"], forKey: "MixGlide.Appearance.v1")
    precondition(store.appearance.themeColor == .blueViolet)
    let classic = MixerAppearance(layout: .classic, palette: .dark, showPercent: false, showSystemAudioProcesses: true)
    store.appearance = classic
    precondition(MixerPreferencesStore(defaults: defaults).appearance == classic)
    var output = SystemOutputControlState(defaultUID: "speakers")
    for (value, symbol) in [(0, "speaker.fill"), (1, "speaker.wave.1.fill"), (33, "speaker.wave.1.fill"),
                            (34, "speaker.wave.2.fill"), (66, "speaker.wave.2.fill"),
                            (67, "speaker.wave.3.fill"), (100, "speaker.wave.3.fill")] {
        output.volume = Double(value) / 100
        precondition(SpeakerIndicator(output: output, software: nil).symbol == symbol)
    }
    output.muted = true
    precondition(SpeakerIndicator(output: output, software: nil).symbol == "speaker.slash.fill")
    output.muted = nil
    output.volume = nil
    var software = SoftwareOutputState(uid: "speakers")
    software.volume = 0.25
    precondition(SpeakerIndicator(output: output, software: software).percent == nil)
    software.phase = .active
    precondition(SpeakerIndicator(output: output, software: software).percent == 25)
    software.muted = true
    precondition(SpeakerIndicator(output: output, software: software).muted)
    output.defaultUID = "other"
    precondition(!SpeakerIndicator(output: output, software: software).muted)
    print("PASS: speaker bands, mute, active software volume and device changes")
    for icon in MixGlideMark.allCases {
        var expected = classic
        expected.menuBarIcon = icon
        store.appearance.menuBarIcon = icon
        precondition(MixerPreferencesStore(defaults: defaults).appearance == expected)
    }
    defaults.set(["menuBarIcon": "future", "meterStyle": "glow"], forKey: "MixGlide.Appearance.v1")
    precondition(store.appearance.menuBarIcon == .sliders && store.appearance.meterStyle == .glow)
    print("PASS: all menu bar icons persist independently and unknown icons fall back to dual sliders")
    defaults.set(["meterStyle": "waveform"], forKey: "MixGlide.Appearance.v1")
    precondition(store.appearance.meterStyle == .waveform && store.appearance.themeColor == .system)
    defaults.set(["meterStyle": "outline", "meterColor": "lavender"], forKey: "MixGlide.Appearance.v1")
    precondition(store.appearance == MixerAppearance(meterStyle: .outline, themeColor: .lavender))
    store.appearance.layout = .classic
    precondition(MixerPreferencesStore(defaults: defaults).appearance.themeColor == .lavender)
    defaults.set(["themeColor": "system", "meterColor": "amber"], forKey: "MixGlide.Appearance.v1")
    precondition(store.appearance.themeColor == .system)
    for style in MixerAppearance.MeterStyle.allCases {
        for color in ThemeColor.allCases {
            let expected = MixerAppearance(meterStyle: style, themeColor: color)
            store.appearance.meterStyle = style
            store.appearance.themeColor = color
            precondition(MixerPreferencesStore(defaults: defaults).appearance == expected)
        }
    }
    print("PASS: system accent default, native tint reset, preserved presets and legacy meter preferences")
    precondition(MeterScale.level(.nan) == 0 && MeterScale.level(2) == 1)
    checkSpectrum()
    defaults.set(["layout": "future", "palette": "light", "meterStyle": "future", "themeColor": "future"], forKey: "MixGlide.Appearance.v1")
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
    defaults.set(Data(#"{"A":{"volume":1.5,"muted":false,"resume":true}}"#.utf8), forKey: "MixGlide.SoftwareVolume.v1")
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
    let key = "MixGlide.PinnedApplications.v1"
    let order = "MixGlide.PinnedOrder.v1"
    defaults.set(Data(#"{"1":{"name":"One","path":"/legacy"}}"#.utf8), forKey: key)
    defaults.set(["2", "1", "1"], forKey: order)
    precondition(store.loadPins().order.ids == ["1"])
    precondition(defaults.stringArray(forKey: order) == ["1"])
    precondition(!String(decoding: defaults.data(forKey: key)!, as: UTF8.self).contains("legacy"))
    defaults.set(Data([0]), forKey: key)
    precondition(store.loadPins().pins.isEmpty && defaults.stringArray(forKey: order) == ["1"])
    print("PASS: isolated mixer preferences, v1 normalization and pin migration")
}

private final class TestHardware: AudioRouteBackend, SoftwareOutputBackend {
    let softwareSignal = Mutex(false)
    let softwareActivations = Mutex(0)
    let softwareCloses = Mutex(0)
    let rejectSoftwareClose = Mutex(false)
    let softwareExclusions = Mutex<[AudioObjectID]>([])
    let applicationFrames = Mutex<UInt64>(0)
    let lastApplicationGain = Mutex<Float?>(nil)
    func supportsSoftwareOutput(_ output: OutputDevice) -> Bool { true }
    func ownAudioProcess() -> AudioObjectID? { 99 }
    func openSoftwareTap(excluding: [AudioObjectID], outputUID: String) -> any SoftwareAudioSession {
        SimulatedSoftwareTap(hardware: self, excluding: excluding)
    }
    enum TapEvent: Equatable {
        case open([AudioObjectID]), update([AudioObjectID]), close([AudioObjectID])
    }
    let inventory = Mutex<[AudioApp]?>(nil)
    let tapEvents = Mutex<[TapEvent]>([])
    // Check every successful tap mutation, including intermediate states that
    // are no longer visible by the time a controller update returns.
    let tapOwners = Mutex<[AudioObjectID: ObjectIdentifier]>([:])
    let rejectUpdates = Mutex(false)
    let rejectClose = Mutex(false)
    let defaultID = Mutex<AudioObjectID>(9)
    let discoveryFails = Mutex(false)
    let scans = Mutex(0)
    let onScan = Mutex<(@Sendable () -> Void)?>(nil)
    let closes = Mutex(0)
    let sameName = Mutex(false)
    let includeIdle = Mutex(false)
    let omitPlayer = Mutex(false)
    let unresolvedPlayer = Mutex(false)
    let includeHelper = Mutex(false)
    let includeBridge = Mutex(false)
    let playerOutputs = Mutex<Set<AudioObjectID>>([9])
    let opened = Mutex<[[AudioObjectID]]>([])
    let layout = Mutex<UInt64>(1)
    let switchDefaultOnStart = Mutex(false)
    let changeFormatOnStart = Mutex(false)
    let activated = Mutex<[AudioObjectID]>([])
    let bluetooth = Mutex(false)
    let headphoneProfile = Mutex(OutputProfile.stereo)
    let startError = Mutex<OSStatus?>(nil)
    let isolationFault = Mutex(false)
    let target = Mutex<AudioObjectID?>(10)
    let starts = Mutex<[AudioObjectID]>([])
    let holds = Mutex(0)
    let clock = Mutex(ContinuousClock.now)
    func devices() -> [OutputDevice] {
        scans.withLock { $0 += 1 }
        let callback = onScan.withLock { action in
            defer { action = nil }
            return action
        }
        callback?()
        var devices = [OutputDevice(id: 9, uid: "speakers", name: "Speakers")]
        if includeBridge.withLock({ $0 }) {
            devices.append(OutputDevice(id: 105, uid: "MiRemoteV2ch_UID", name: "MiRemoteV 2ch", profile: .inputStreams))
        }
        if let id = target.withLock({ $0 }) {
            devices.append(OutputDevice(id: id, uid: "headphones", name: sameName.withLock { $0 } ? "Speakers" : "Headphones",
                                        profile: headphoneProfile.withLock { $0 },
                                        transport: bluetooth.withLock { $0 } ? kAudioDeviceTransportTypeBluetooth : 0))
        }
        return devices
    }
    func defaultOutput() -> AudioObjectID { defaultID.withLock { $0 } }
    func fingerprint(_ output: OutputDevice) -> [UInt64] {
        [output.profile == .duplexCandidate ? 1 : 0, layout.withLock { $0 }]
    }
    func apps(cache: inout [AudioObjectID: CachedProcessOwner], liveObjects: inout Set<AudioObjectID>) throws -> [AudioApp] {
        if discoveryFails.withLock({ $0 }) { throw HALFailure(operation: "Missing inventory", code: -1) }
        if let rows = inventory.withLock({ $0 }) {
            liveObjects = Set(rows.flatMap(\.processes))
            return rows
        }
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
                result.append(AudioApp(id: "1", name: "One", processes: processes, active: true, sourceDevices: playerOutputs.withLock { $0 }))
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
        tapEvents.withLock { $0.append(.open(processes)) }
        return StalledSession(hardware: self, processes: processes)
    }
}

private final class StalledSession: ApplicationAudioSession {
    var isolation: RouteIsolation?
    var isolationFailed: Bool { hardware.isolationFault.withLock { $0 } }
    let hardware: TestHardware
    var processes: [AudioObjectID]
    var outputID: AudioObjectID = 0
    var outputUID: String?
    var sourceMuteRequested = true
    var renderedFrames: UInt64 { hardware.applicationFrames.withLock { $0 } }
    var cleanupError: HALFailure? { nil }

    init(hardware: TestHardware, processes: [AudioObjectID]) {
        self.hardware = hardware
        self.processes = processes
        trackMembership(from: [], to: processes)
    }
    private func trackMembership(from previous: [AudioObjectID], to next: [AudioObjectID]) {
        let session = ObjectIdentifier(self)
        hardware.tapOwners.withLock { owners in
            for id in previous {
                precondition(owners[id] == session, "Tap does not own process \(id)")
                owners.removeValue(forKey: id)
            }
            for id in next {
                precondition(owners[id] == nil, "Overlapping taps on process \(id)")
                owners[id] = session
            }
        }
    }
    func updateProcesses(_ ids: [AudioObjectID]) throws {
        guard ids != processes else { return }
        if hardware.rejectUpdates.withLock({ $0 }) { throw HALFailure(operation: "Mock tap update", code: -1) }
        trackMembership(from: processes, to: ids)
        hardware.tapEvents.withLock { $0.append(.update(ids)) }
        processes = ids
    }
    func requestSourceMute() { sourceMuteRequested = true }
    func start(output: OutputDevice) throws {
        hardware.starts.withLock { $0.append(output.id) }
        if let error = hardware.startError.withLock({ $0 }) { throw audioStartFailure(error) }
        outputID = output.id
        outputUID = output.uid
        if hardware.switchDefaultOnStart.withLock({ $0 }) { hardware.defaultID.withLock { $0 = 10 } }
        if hardware.changeFormatOnStart.withLock({ $0 }) { hardware.layout.withLock { $0 += 1 } }
    }
    func hold() {
        outputID = 0
        outputUID = nil
        hardware.holds.withLock { $0 += 1 }
    }
    func setGain(_ gain: Float) {
        hardware.lastApplicationGain.withLock { $0 = gain }
        if gain > 0 { hardware.activated.withLock { $0.append(outputID) } }
    }
    func silenceOutput() {}
    func close() -> Bool {
        if hardware.rejectClose.withLock({ $0 }) { return false }
        trackMembership(from: processes, to: [])
        hardware.tapEvents.withLock { $0.append(.close(processes)) }
        hardware.closes.withLock { $0 += 1 }
        return true
    }
    func setMetering(_ enabled: Bool) {}
    func takeInputPeak() -> Float? { nil }
    func takeSpectrum(enabled: Bool) -> SpectrumWindow? { nil }
}

private final class SimulatedSoftwareTap: SoftwareAudioSession {
    let hardware: TestHardware
    var processes: [AudioObjectID]
    var outputID: AudioObjectID = 0
    var renderedFrames: UInt64 { 512 } // A silent callback must never count as a signal.
    var nonzeroFrames: UInt64 { hardware.softwareSignal.withLock { $0 } ? 1 : 0 }

    init(hardware: TestHardware, excluding: [AudioObjectID]) {
        self.hardware = hardware
        processes = excluding
        hardware.softwareExclusions.withLock { $0 = excluding }
    }
    func start(output: OutputDevice) { outputID = output.id }
    func updateProcesses(_ ids: [AudioObjectID]) {
        processes = ids
        hardware.softwareExclusions.withLock { $0 = ids }
    }
    func activateSoftwareOutput() {
        precondition(nonzeroFrames > 0)
        hardware.softwareActivations.withLock { $0 += 1 }
    }
    func setGain(_ gain: Float) {}
    func close() -> Bool {
        hardware.softwareCloses.withLock { $0 += 1 }
        return !hardware.rejectSoftwareClose.withLock { $0 }
    }
}

@MainActor func checkSoftwareVerification() async {
    let intent = RouteRevision()
    let hardware = TestHardware()
    let controller = AudioController(intent: intent, backend: hardware, now: { hardware.clock.withLock { $0 } })
    let prefs = ["1": Preference(volume: 67, name: "Browser")]
    let revision = intent.advance()
    var latest: AudioSnapshot?
    await controller.start(monitorHardware: false) { snapshot in
        if snapshot.sequence > latest?.sequence ?? 0 { latest = snapshot }
    }
    func scan(after delay: Duration = .zero) async {
        hardware.clock.withLock { $0 += delay }
        await controller.update(preferences: prefs, enabled: true, revision: revision, scan: true)
    }
    func waitFor(_ phase: SoftwareOutputState.Phase?) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while latest?.softwareOutput?.phase != phase {
            precondition(ContinuousClock.now < deadline, "Missing software output phase")
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
    func begin() async {
        await controller.enableSoftwareOutput(uid: "speakers", preference: nil)
        await waitFor(.checking)
    }

    hardware.includeIdle.withLock { $0 = true }
    hardware.includeBridge.withLock { $0 = true }
    hardware.applicationFrames.withLock { $0 = 1024 }
    await scan()
    await begin()
    let original = latest!.softwareOutput!.token
    precondition(hardware.softwareExclusions.withLock { $0 } == [1, 99, 165])
    await scan(after: .milliseconds(449))
    precondition(hardware.softwareCloses.withLock { $0 } == 0)
    await scan(after: .milliseconds(1))
    await waitFor(.needsPlayback(.anotherApp))
    let instruction = latest!.softwareOutput!
    precondition(!instruction.needsMonitoring && SoftwareVolumePreference(instruction) == nil)
    precondition(!instruction.returningToOriginalVolumeMayBeLouder && latest!.routes.rendering.contains("1"))
    precondition(hardware.lastApplicationGain.withLock { $0 } == 0.67)
    precondition(hardware.softwareCloses.withLock { $0 } == 1 && hardware.closes.withLock { $0 } == 0)

    let managed = AudioApp(id: "1", name: "Browser", processes: [1], active: true, sourceDevices: [9])
    var other = AudioApp(id: "2", name: "Player", processes: [2], active: true, sourceDevices: [9])
    hardware.inventory.withLock { $0 = [managed, other] }
    await begin()
    await controller.disableSoftwareOutput(token: original)
    await scan(after: .milliseconds(500))
    precondition(hardware.softwareCloses.withLock { $0 } == 1)
    other.sourceDevices = []
    other.sourceDevicesKnown = false
    hardware.inventory.withLock { $0 = [managed, other] }
    await scan(after: .milliseconds(2499))
    precondition(hardware.softwareCloses.withLock { $0 } == 1)
    await scan(after: .milliseconds(1))
    await waitFor(.needsPlayback(.noSignal))
    precondition(hardware.softwareActivations.withLock { $0 } == 0)

    // A real signal from the master tap takes precedence over incomplete app metadata.
    hardware.inventory.withLock { $0 = [managed] }
    await begin()
    hardware.softwareSignal.withLock { $0 = true }
    await scan(after: .milliseconds(450))
    await waitFor(.active)
    precondition(hardware.softwareActivations.withLock { $0 } == 1)
    await controller.disableSoftwareOutput(token: latest!.softwareOutput!.token)
    await waitFor(nil)
    hardware.softwareSignal.withLock { $0 = false }
    await begin()
    await controller.disableSoftwareOutput(token: latest!.softwareOutput!.token)
    await waitFor(nil)
    await begin()
    hardware.defaultID.withLock { $0 = 10 }
    await scan(after: .milliseconds(500))
    precondition(hardware.softwareCloses.withLock { $0 } == 5)
    await controller.shutdown()

    // No panel timer or HAL notification. Only the scheduled check can perform this scan.
    let isolated = TestHardware()
    isolated.rejectSoftwareClose.withLock { $0 = true }
    let automatic = AudioController(intent: intent, backend: isolated)
    var scheduled: AudioSnapshot?
    await automatic.start(monitorHardware: false) { snapshot in
        if snapshot.sequence > scheduled?.sequence ?? 0 { scheduled = snapshot }
    }
    await automatic.update(preferences: prefs, enabled: true, revision: revision, scan: true)
    await automatic.enableSoftwareOutput(uid: "speakers", preference: nil)
    let deadline = ContinuousClock.now + .seconds(5)
    while ContinuousClock.now < deadline {
        if case .releaseUnconfirmed = scheduled?.softwareOutput?.phase { break }
        try? await Task.sleep(for: .milliseconds(10))
    }
    guard case .releaseUnconfirmed = scheduled?.softwareOutput?.phase else { preconditionFailure("Cleanup warning lost") }
    precondition(isolated.softwareActivations.withLock { $0 } == 0)
    isolated.rejectSoftwareClose.withLock { $0 = false }
    await automatic.shutdown()
    print("PASS: software volume verifies its own signal, ends managed-only checks early, bounds silence, and honors retry, cancellation, device changes and cleanup")
}

@MainActor func checkHeadphoneStartup() async {
    let hardware = TestHardware()
    let intent = RouteRevision()
    let controller = AudioController(intent: intent, backend: hardware, now: { hardware.clock.withLock { $0 } })
    var latest: AudioSnapshot?
    await controller.start(monitorHardware: false) { snapshot in
        if snapshot.sequence > latest?.sequence ?? 0 { latest = snapshot }
    }
    hardware.bluetooth.withLock { $0 = true }
    var preferences = ["1": Preference(volume: 35, name: "One")]
    func advance(_ ms: Int, scan: Bool = true, retry: RouteRetry = .none) async {
        hardware.clock.withLock { $0 += .milliseconds(ms) }
        let revision = intent.advance()
        await controller.update(preferences: preferences, enabled: true, revision: revision, scan: scan, retry: retry)
        let deadline = ContinuousClock.now + .seconds(3)
        while latest?.revision != revision {
            precondition(ContinuousClock.now < deadline)
            await Task.yield()
        }
    }
    func starts() -> [AudioObjectID] { hardware.starts.withLock { $0 } }
    await advance(0)
    hardware.defaultID.withLock { $0 = 10 }
    await advance(1000)
    await advance(400)
    precondition(starts() == [9] && hardware.holds.withLock { $0 } == 1)
    hardware.startError.withLock { $0 = kAudioHardwareNotReadyError }
    await advance(100)
    await advance(499)
    preferences["1"]?.volume = 24
    await advance(1, scan: false)
    precondition(starts() == [9, 10], "Gain edits cannot consume a scheduled retry")
    hardware.startError.withLock { $0 = nil }
    await advance(0)
    precondition(starts() == [9, 10, 10] && hardware.activated.withLock { $0 } == [9, 10])
    precondition(hardware.lastApplicationGain.withLock { $0 } == preferences["1"]?.gain)

    // A mode change can expose physical input or a single output channel.
    for blocked in [OutputProfile.inputStreams, .channelLayout] {
        hardware.headphoneProfile.withLock { $0 = blocked }
        await advance(5000)
        precondition(starts().count == 3)
    }
    hardware.headphoneProfile.withLock { $0 = .stereo }
    hardware.layout.withLock { $0 = 44100 }
    hardware.startError.withLock { $0 = kAudioHardwareNotReadyError }
    await advance(0)
    await advance(500)
    for (index, delay) in [500, 1500, 3000].enumerated() {
        await advance(delay - 1)
        precondition(starts().count == 4 + index)
        await advance(1)
    }
    await advance(10000)
    precondition(starts().count == 7, "Persistent startup failure must stop after three retries")
    for _ in 0..<8 {
        hardware.layout.withLock { $0 += 1 }
        await advance(50)
    }
    hardware.headphoneProfile.withLock { $0 = .inputStreams }
    await advance(1000)
    hardware.headphoneProfile.withLock { $0 = .stereo }
    await advance(1000)
    await advance(1000)
    precondition(starts().count == 7, "Fingerprint churn must not renew a spent retry budget")
    precondition(latest?.hasUnverifiedAudioStart == false)
    precondition(latest?.routes.notices["1"]?.failure == .init(stage: .outputStart, code: kAudioHardwareNotReadyError, retryPending: false))
    for status: OSStatus in [kAudioHardwareIllegalOperationError, -3, -30] {
        hardware.startError.withLock { $0 = status }
        await advance(0, retry: .apps(["1"]))
        let count = starts().count
        await advance(10000)
        precondition(starts().count == count, "Permission and unsupported format failures must stay stopped")
    }
    hardware.startError.withLock { $0 = kAudioHardwareNotReadyError }
    await advance(0, retry: .all)
    let count = starts().count
    hardware.defaultID.withLock { $0 = 9 }
    hardware.startError.withLock { $0 = nil }
    hardware.layout.withLock { $0 = 48000 }
    await advance(100)
    await advance(1000)
    precondition(starts().count == count + 1 && starts().last == 9, "Obsolete headphone retry fired")
    preferences["1"]?.outputUID = "headphones"
    hardware.startError.withLock { $0 = kAudioHardwareNotReadyError }
    await advance(0)
    hardware.target.withLock { $0 = nil }
    await advance(1000)
    await advance(5000)
    precondition(starts().count == count + 2 && starts().last == 10, "Explicit output fell back to speakers")
    hardware.target.withLock { $0 = 11 }
    hardware.headphoneProfile.withLock { $0 = .duplexCandidate }
    hardware.startError.withLock { $0 = nil }
    await advance(0)
    await advance(750)
    precondition(starts().last == 11)
    let connected = starts().count
    hardware.layout.withLock { $0 += 1 }
    hardware.isolationFault.withLock { $0 = true }
    await advance(750)
    hardware.isolationFault.withLock { $0 = false }
    await advance(5000)
    await advance(5000)
    hardware.inventory.withLock { $0 = [AudioApp(id:"1", name:"One", processes:[1], active:false, sourceDevices:[11])] }
    await advance(500)
    hardware.inventory.withLock { $0 = nil }
    await advance(500)
    await controller.setSleeping(true)
    await controller.setSleeping(false)
    await advance(500)
    precondition(starts().count == connected, "Never auto-retry failed microphone isolation")
    precondition(latest?.routes.notices["1"]?.failure?.code == RouteFailureInfo.isolationCode)
    preferences["1"]?.outputUID = "speakers"
    await advance(500)
    precondition(starts().last == 9)
    preferences["1"]?.outputUID = "headphones"
    await advance(500)
    precondition(starts().count == connected + 1)
    await advance(500, retry: .apps(["1"]))
    precondition(starts().count == connected + 2 && starts().last == 11)
    await controller.shutdown()
    print("PASS: Bluetooth settling, delayed recovery, mode changes, bounded retries, permission and format exclusions, disconnect")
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
    for flags in 0..<32 {
        let cadence = ScanCadence.select(visible: flags & 1 != 0, processing: flags & 2 != 0,
                                         hasCustomRoutes: flags & 16 != 0, softwareOutput: flags & 4 != 0, settled: flags & 8 == 0)
        precondition(cadence == ([0, 2, 16].contains(flags) ? .idle : .responsive))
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
    print("PASS: 32 scan conditions, output transition, isolated rendering and retained safety evidence")
}

private func checkTransientRouting() async {
    let hardware = TestHardware()
    let intent = RouteRevision()
    let controller = AudioController(intent: intent, backend: hardware)
    func update(scan: Bool = true) async {
        await controller.update(preferences: ["1": Preference(volume: 30, name: "One")],
                                enabled: true, revision: intent.advance(), scan: scan)
    }
    hardware.switchDefaultOnStart.withLock { $0 = true }
    await update()
    hardware.switchDefaultOnStart.withLock { $0 = false }
    hardware.defaultID.withLock { $0 = 9 }
    await update(scan: false)
    precondition(hardware.activated.withLock { $0.isEmpty } && hardware.starts.withLock { $0 == [9] })
    await update()
    precondition(hardware.activated.withLock { $0 == [9] } && hardware.opened.withLock { $0 == [[1]] })
    await controller.shutdown()

    print("PASS: default returns before rescan, gain fenced until confirmed")
}

private func checkBridgeRecovery() async {
    let intent = RouteRevision()
    let bridge = TestHardware()
    bridge.includeBridge.withLock { $0 = true }
    let attempts = Mutex(0)
    let mixer = AudioController(intent: intent, backend: bridge, makeMonitor: { _ in
        attempts.withLock { $0 += 1 }
        throw HALFailure(operation: "Simulated monitor failure", code: -1)
    })
    func observe(_ outputs: Set<AudioObjectID>) async {
        bridge.playerOutputs.withLock { $0 = outputs }
        await mixer.update(preferences: ["1": Preference(volume: 30, name: "One")],
                           enabled: true, revision: intent.advance(), scan: true)
    }
    await observe([9, 105])
    precondition(bridge.opened.withLock { $0.isEmpty })
    bridge.unresolvedPlayer.withLock { $0 = true }
    await observe([])
    bridge.unresolvedPlayer.withLock { $0 = false }
    await observe([])
    bridge.includeBridge.withLock { $0 = false }
    await observe([9, 105])
    precondition(bridge.opened.withLock { $0.isEmpty })
    await observe([9])
    precondition(bridge.opened.withLock { $0 == [[1]] })
    bridge.includeBridge.withLock { $0 = true }
    await observe([105])
    precondition(bridge.closes.withLock { $0 == 1 })
    bridge.omitPlayer.withLock { $0 = true }
    await observe([])
    bridge.omitPlayer.withLock { $0 = false }
    await observe([])
    precondition(bridge.opened.withLock { $0.count == 2 })
    await observe([105])
    await mixer.setMetersRequested(true, generation: 1)
    bridge.playerOutputs.withLock { $0 = [] }
    await mixer.update(preferences: [:], enabled: false, revision: intent.advance(), scan: true)
    precondition(attempts.withLock { $0 == 0 })
    bridge.playerOutputs.withLock { $0 = [9] }
    await mixer.update(preferences: [:], enabled: false, revision: intent.advance(), scan: true)
    precondition(attempts.withLock { $0 == 1 })
    print("PASS: bridge excluded from routing and meters through gaps, released on confirmed exit or normal output")
    await mixer.shutdown()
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

private func checkProcessTransfers() async {
    let previous = AudioApp(id: "old", name: "Z", processes: [1], active: true, sourceDevices: [9])
    let browser = AudioApp(id: "browser", name: "A", processes: [1], active: true, sourceDevices: [9])
    let unknown = AudioApp(id: "com.apple.WebKit.GPU.unresolved.426", name: "WebKit",
                           processes: [1], active: true, sourceDevices: [9])
    let muted = ["old": Preference(muted: true, name: "Z")]
    var customized = muted
    customized["browser"] = Preference(volume: 65, name: "A")
    let hardware = TestHardware()
    let intent = RouteRevision()
    let controller = AudioController(intent: intent, backend: hardware)
    func scan(_ rows: [AudioApp], _ preferences: [String: Preference]) async {
        hardware.inventory.withLock { $0 = rows }
        await controller.update(preferences: preferences, enabled: true, revision: intent.advance(), scan: true)
    }
    func events() -> [TestHardware.TapEvent] {
        hardware.tapEvents.withLock { events in
            defer { events.removeAll() }
            return events
        }
    }
    await scan([previous], muted)
    await scan([unknown], muted)
    precondition(events() == [.open([1])] && hardware.holds.withLock { $0 == 1 })
    await scan([browser], muted)
    let stillHeld = await controller.holdsAudioResources
    precondition(!stillHeld && events() == [.close([1])], "A confirmed new owner must not inherit the old mute")
    await scan([previous], customized)
    await scan([browser], customized)
    precondition(events() == [.open([1]), .close([1]), .open([1])])
    await scan([], customized)
    precondition(events() == [.close([1])])

    // The new owner sorts first. Only the moved process may leave the old tap.
    var both = previous
    both.processes = [1, 3]
    var sibling = previous
    sibling.processes = [3]
    await scan([both], customized)
    await scan([sibling, browser], customized)
    precondition(events() == [.open([1, 3]), .update([3]), .open([1])])
    await scan([], customized)
    _ = events()

    await scan([both], customized)
    hardware.rejectUpdates.withLock { $0 = true }
    await scan([sibling, browser], customized)
    await controller.update(preferences: customized, enabled: true, revision: intent.advance(), scan: false)
    precondition(events() == [.open([1, 3])], "A failed detach cannot authorize a second tap")
    hardware.rejectUpdates.withLock { $0 = false }
    await scan([sibling, browser], customized)
    precondition(events() == [.update([3]), .open([1])])
    await scan([], customized)
    _ = events()

    // The receiver already plays through its own tap. A failed transfer must
    // fence that partial route too, then restart both only after confirmation.
    var receiver = browser
    receiver.processes = [4]
    await scan([both, receiver], customized)
    _ = events()
    let starts = hardware.starts.withLock { $0.count }
    receiver.processes = [1, 4]
    hardware.rejectUpdates.withLock { $0 = true }
    await scan([sibling, receiver], customized)
    precondition(events().isEmpty && hardware.starts.withLock { $0.count == starts })
    hardware.rejectUpdates.withLock { $0 = false }
    await scan([sibling, receiver], customized)
    precondition(events() == [.update([3]), .update([1, 4])])
    precondition(hardware.starts.withLock { $0.count == starts + 2 })
    await scan([], customized)
    _ = events()

    var unresolvedSibling = unknown
    unresolvedSibling.processes = [3]
    await scan([both], customized)
    await scan([unresolvedSibling, browser], customized)
    await scan([sibling, browser], customized)
    precondition(events() == [.open([1, 3]), .update([3]), .open([1])],
                 "A different, unresolved member must keep its tap throughout the transfer")
    await scan([], customized)
    _ = events()

    await scan([previous], customized)
    hardware.rejectClose.withLock { $0 = true }
    await scan([browser], customized)
    precondition(events() == [.open([1])], "Even an unconfirmed close must block a conflicting tap")
    hardware.rejectClose.withLock { $0 = false }
    await controller.shutdown()
    precondition(events() == [.close([1])])
    print("PASS: missing owner retains mute, confirmed transfers detach first, failed updates or cleanup block overlap")
}

private func checkProcessTransferStress() async {
    let hardware = TestHardware()
    let intent = RouteRevision()
    let controller = AudioController(intent: intent, backend: hardware)
    let owners = ["A", "B", "C", "D", "com.apple.WebKit.GPU.unresolved.777", "com.hd838a.RemoteMic"]
    let preferences = [
        "A": Preference(volume: 46, name: "A"),
        "B": Preference(muted: true, name: "B"),
        "C": Preference(volume: 80, outputUID: "headphones", name: "C")
    ]
    // Fixed seed and owner order make the inventory sequence reproducible.
    // The extra bucket represents processes that have exited.
    var seed: UInt64 = 0x520053
    for step in 0..<3_000 {
        var groups = Array(repeating: [AudioObjectID](), count: owners.count + 1)
        for process: AudioObjectID in 1...12 {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            groups[Int(seed >> 32) % groups.count].append(process)
        }
        let rows = owners.indices.filter { !groups[$0].isEmpty }.map { i in
            AudioApp(id: owners[i], name: owners[i], processes: groups[i], active: true, sourceDevices: [9])
        }
        hardware.inventory.withLock { $0 = rows }
        hardware.rejectUpdates.withLock { $0 = step.isMultiple(of: 13) }
        hardware.discoveryFails.withLock { $0 = step.isMultiple(of: 17) }
        await controller.update(preferences: preferences, enabled: !step.isMultiple(of: 37),
                                revision: intent.advance(), scan: true)
        if step.isMultiple(of: 5) {
            await controller.update(preferences: preferences, enabled: true, revision: intent.advance(), scan: false)
        }
        if step.isMultiple(of: 43) {
            await controller.setSleeping(true)
            await controller.setSleeping(false)
        }
    }
    await controller.shutdown()
    let opened = hardware.opened.withLock { $0.count }
    precondition(opened > 0 && hardware.closes.withLock { $0 == opened })
    precondition(hardware.tapOwners.withLock { $0.isEmpty }, "Shutdown must release every process")
    print("PASS: 3000 inventories across 12 audio objects, no overlapping taps, all sessions released")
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
    let holding = await controller.holdsAudioResources
    precondition(holding, "The menu bar must still indicate a held tap after discovery fails")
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
    let afterFailure = await controller.holdsAudioResources
    precondition(!afterFailure, "A failed request alone must not show an active audio session")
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

private extension AudioController {
    // Holding the actor makes the queued burst deterministic without sleeps.
    func queueBurst() -> Task<Void, Never> {
        let first = enqueueHardwareScan()!
        for _ in 1..<100 { precondition(enqueueHardwareScan() == nil) }
        return first
    }
}

private func checkHardwareScans() async {
    let hardware = TestHardware()
    let intent = RouteRevision()
    let controller = AudioController(intent: intent, backend: hardware)
    let followUp = Mutex<Task<Void, Never>?>(nil)
    hardware.onScan.withLock { action in
        action = {
            followUp.withLock { $0 = controller.enqueueHardwareScan() }
        }
    }
    let first = await controller.queueBurst()
    await first.value
    let next = followUp.withLock { $0 }!
    await next.value
    precondition(hardware.scans.withLock { $0 } == 2)

    await controller.setSleeping(true)
    await controller.queueBurst().value
    await controller.update(preferences: [:], enabled: true, revision: intent.advance(), scan: true)
    precondition(hardware.scans.withLock { $0 } == 2)
    await controller.setSleeping(false)
    precondition(hardware.scans.withLock { $0 } == 3)
    await controller.shutdown()
    await controller.queueBurst().value
    precondition(hardware.scans.withLock { $0 } == 3)
    print("PASS: 100 queued HAL events coalesce, mid-scan change retained, sleep/wake and shutdown fenced")
}

private final class MeterProbe: Sendable {
    struct Counts: Equatable {
        var created = 0
        var closed = 0
        var released = 0
    }
    let counts = Mutex(Counts())
    let failClose = Mutex(false)
}

private final class TestMeter: MeterSession {
    let processes: [AudioObjectID]
    let probe: MeterProbe
    init(_ processes: [AudioObjectID], _ probe: MeterProbe) {
        self.processes = processes
        self.probe = probe
        probe.counts.withLock { $0.created += 1 }
    }
    func startMonitoring() {}
    func takeInputPeak() -> Float? { 0.5 }
    func takeSpectrum(enabled: Bool) -> SpectrumWindow? {
        enabled ? SpectrumWindow(rate: 48000, left: [1], right: [0]) : nil
    }
    func close() -> Bool {
        probe.counts.withLock { $0.closed += 1 }
        return !probe.failClose.withLock { $0 }
    }
    deinit { probe.counts.withLock { $0.released += 1 } }
}

private func checkMeterBoundaries() {
    var subscription = MeterSubscription()
    precondition(!subscription.update(enabled: false, visible: true))
    precondition(!subscription.update(enabled: true, visible: false))
    precondition(subscription.update(enabled: true, visible: true))
    precondition(!subscription.update(enabled: true, visible: true))
    precondition(subscription.requested && subscription.generation == 1)
    precondition(subscription.update(enabled: true, visible: false))
    precondition(!subscription.update(enabled: false, visible: false))
    precondition(!subscription.requested && subscription.generation == 2)

    let probe = MeterProbe()
    let monitors = MeterMonitors { TestMeter($0, probe) }
    var app = AudioApp(id: "1", name: "Player", processes: [1, 2], active: true, sourceDevices: [9])
    monitors.reconcile([app], excluding: [])
    app.processes.reverse()
    monitors.reconcile([app], excluding: [])
    let levels = monitors.readout(spectrumIDs: [])
    precondition(levels.peaks == ["1": 0.5] && levels.windows.isEmpty)
    precondition(monitors.readout(spectrumIDs: ["1"]).windows["1"]?.left == [1])
    let hidden = monitors.readout(spectrumIDs: ["other"])
    precondition(hidden.peaks == ["1": 0.5] && hidden.windows.isEmpty)
    precondition(monitors.readout(spectrumIDs: ["1"]).windows.count == 1)
    precondition(probe.counts.withLock { $0.created } == 1)
    app.processes = [1, 3]
    monitors.reconcile([app], excluding: [])
    precondition(probe.counts.withLock { $0 } == .init(created: 2, closed: 1, released: 1))
    monitors.reconcile([app], excluding: [3])
    precondition(!monitors.hasStream && monitors.readout(spectrumIDs: []).peaks.isEmpty)
    precondition(probe.counts.withLock { $0 } == .init(created: 2, closed: 2, released: 2))
    monitors.shutdown()
    print("PASS: meter demand transitions, process reordering, replacement and partial route overlap")
}

private func checkMeterLifecycle() async {
    checkMeterBoundaries()
    let probe = MeterProbe()
    let intent = RouteRevision()
    let controller = AudioController(intent: intent, backend: FailingRoutes(),
                                     makeMonitor: { TestMeter($0, probe) })
    await controller.update(preferences: [:], enabled: true, revision: intent.advance(), scan: true)
    for cycle in UInt64(1)...500 {
        await controller.setMetersRequested(true, generation: 2 * cycle - 1)
        await controller.setMetersRequested(false, generation: 2 * cycle)
    }
    precondition(probe.counts.withLock { $0 } == .init(created: 1000, closed: 1000, released: 1000))

    await controller.setMetersRequested(true, generation: 1001)
    let monitoring = await controller.holdsAudioResources
    precondition(monitoring)
    probe.failClose.withLock { $0 = true }
    await controller.setMetersRequested(false, generation: 1002)
    let uncertain = await controller.holdsAudioResources
    precondition(uncertain, "Keep indicating an audio session while teardown is unconfirmed")
    probe.failClose.withLock { $0 = false }
    await controller.setMetersRequested(true, generation: 1003)
    precondition(probe.counts.withLock { $0 } == .init(created: 1002, closed: 1002, released: 1000))
    await controller.shutdown()
    await controller.shutdown()
    let released = await controller.holdsAudioResources
    precondition(!released)
    precondition(probe.counts.withLock { $0 } == .init(created: 1002, closed: 1004, released: 1002))
    print("PASS: 500 meter cycles, status tracks pending cleanup and both failed closes retried once at shutdown")
}

func checkRouteActivation() async {
    await checkMeterLifecycle()
    await checkHardwareScans()
    await checkTransientRouting()
    await checkBridgeRecovery()
    await checkUnresolvedPlayer()
    await checkProcessTransfers()
    await checkProcessTransferStress()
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

@MainActor private func checkManagedApps() async {
    let suite = "local.mixglide.managed." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MixerPreferencesStore(defaults: defaults)
    let hardware = TestHardware()
    hardware.omitPlayer.withLock { $0 = true }
    let first = "org.example.first", second = "org.example.second"
    store.savePins([first: PinnedApplication(name: "Same"), second: PinnedApplication(name: "Same")])
    store.saveOrder(PinnedOrder(saved: [second, first], pins: store.loadPins().pins))
    store.ignoredApps = [first: "Same"]
    store.saveDeviceVolumes(DeviceVolumeMemory([first: ["speakers": 20], "memory.only": [:]]))
    store.saveRoutes([first: Preference(volume: 32, muted: true, outputUID: "speakers", name: "Same", outputName: "Old"),
                      "output.only": Preference(outputUID: "usb", name: "Player"),
                      "volume.only": Preference(volume: 30, name: "Other")])
    let model = MixerModel(store: store, backend: hardware)
    let rows = model.managedApps
    precondition(rows.count == 4 && rows.filter { $0.name == "Same" }.map(\.id) == [first, second])
    guard let row = rows.first(where: { $0.id == first }) else { preconditionFailure() }
    precondition(row.ignored && row.remembersVolume && row.pinned && row.outputUID == "speakers")
    model.followSystemForSavedApp(first, replacing: "stale")
    precondition(model.preferences[first]?.outputUID == "speakers")
    model.unpinSavedApp(first)
    model.unpinSavedApp(first)
    precondition(store.loadPins().order.ids == [second])
    model.followSystemForSavedApp(first, replacing: "speakers")
    precondition(store.deviceVolumes().volume(first, uid: "speakers") == 20)
    model.forgetSavedVolumes(first)
    model.followSystemForSavedApp("output.only", replacing: "usb")
    precondition(model.managedApps.first { $0.id == first }?.ignored == true)
    precondition(model.managedApps.contains { $0.id == "memory.only" && $0.name == $0.id })
    await model.shutdown()
    let saved = store.routes()
    precondition(saved[first] == Preference(volume: 32, muted: true, name: "Same"))
    precondition(saved["output.only"] == nil && saved["volume.only"]?.volume == 30)
    precondition(!store.deviceVolumes().enabled(first) && store.deviceVolumes().enabled("memory.only"))
    let reopened = MixerModel(store: store, backend: hardware)
    reopened.restoreIgnoredApp(first)
    precondition(Set(reopened.managedApps.map(\.id)) == [second, "memory.only"])
    await reopened.shutdown()
    precondition(hardware.opened.withLock { $0.isEmpty })
    print("PASS: offline settings merge, duplicate names, stale output, selective removal and restart")
}

@MainActor private func waitForMixer(_ condition: () -> Bool) async {
    for _ in 0..<200 {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
    preconditionFailure("Timed out waiting for mixer snapshot")
}

@MainActor private func checkLiveMeterPreference() async {
    let suite = "local.mixglide.meters." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MixerPreferencesStore(defaults: defaults)
    let hardware = TestHardware()
    let probe = MeterProbe()
    func launch() -> MixerModel {
        MixerModel(store: MixerPreferencesStore(defaults: defaults), backend: hardware) { intent, backend in
            AudioController(intent: intent, backend: backend, makeMonitor: { TestMeter($0, probe) })
        }
    }
    store.appearance = MixerAppearance(meterStyle: .waveform, themeColor: .amber)
    let first = launch()
    precondition(!first.liveMetersEnabled)
    first.toggleLiveMeters()
    precondition(store.liveMetersEnabled && !first.holdsAudioResources)
    await first.shutdown()

    let restored = launch()
    await waitForMixer { restored.outputInventoryKnown && restored.apps.count == 1 }
    precondition(probe.counts.withLock { $0 } == .init())
    precondition(restored.liveMetersEnabled && !restored.enabled && !restored.holdsAudioResources)
    restored.setMeterPanelVisible(true)
    await waitForMixer { restored.holdsAudioResources && restored.meterPeaks.value["1"] == 0.5 }
    precondition(probe.counts.withLock { $0 } == .init(created: 1))
    restored.setMeterPanelVisible(false)
    await waitForMixer { !restored.holdsAudioResources && restored.meterPeaks.value.isEmpty }
    precondition(probe.counts.withLock { $0 } == .init(created: 1, closed: 1, released: 1))
    precondition(restored.liveMetersEnabled && store.liveMetersEnabled)
    restored.toggleLiveMeters()
    await restored.shutdown()

    let disabled = launch()
    precondition(!disabled.liveMetersEnabled && !store.liveMetersEnabled)
    precondition(disabled.appearance == MixerAppearance(meterStyle: .waveform, themeColor: .amber))
    disabled.setMeterPanelVisible(true)
    await waitForMixer { disabled.outputInventoryKnown && disabled.apps.count == 1 }
    await disabled.shutdown()
    precondition(probe.counts.withLock { $0.created } == 1)
    print("PASS: restored meters start on panel open, publish peaks, release on close and stay off after opt-out")
}

@MainActor private func checkFavoriteBeforeConsent() async {
    let suite = "local.mixglide.favorite-consent." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MixerPreferencesStore(defaults: defaults)
    let hardware = TestHardware()
    hardware.omitPlayer.withLock { $0 = true }
    store.savePins(["1": PinnedApplication(name: "Meeting")])
    let model = MixerModel(store: store, backend: hardware)
    await waitForMixer { model.outputInventoryKnown && model.apps.count == 1 }
    let favorite = model.apps[0]
    precondition(model.showIntroduction && model.isOfflineFavorite(favorite))
    model.setVolume(for: favorite, to: 35)
    precondition(!model.needsConsent && !store.enabled)
    await model.shutdown()
    precondition(hardware.opened.withLock { $0.isEmpty })

    let reopened = MixerModel(store: store, backend: hardware)
    await waitForMixer { reopened.outputInventoryKnown && reopened.apps.count == 1 }
    precondition(reopened.preference(favorite).volume == 35 && reopened.isOfflineFavorite(favorite))
    hardware.omitPlayer.withLock { $0 = false }
    reopened.retryAll()
    await waitForMixer { reopened.apps.first?.processes == [1] }
    precondition(!reopened.needsConsent && !store.enabled && !reopened.holdsAudioResources)
    precondition(hardware.opened.withLock { $0.isEmpty })
    reopened.setVolume(for: reopened.apps[0], to: 40)
    precondition(reopened.needsConsent && !store.enabled)
    reopened.needsConsent = false
    reopened.toggleEnabled()
    await waitForMixer { hardware.lastApplicationGain.withLock { $0 == 0.4 } }
    precondition(store.enabled && !store.showIntroduction)
    await reopened.shutdown()
    print("PASS: offline favorite survives restart and waits for consent before processing")
}

@MainActor private func checkOfflineFavorites() async {
    let suite = "local.mixglide.favorites." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MixerPreferencesStore(defaults: defaults)
    let hardware = TestHardware()
    hardware.omitPlayer.withLock { $0 = true }
    store.enabled = true
    let pins = ["1": PinnedApplication(name: "Meeting"), "2": PinnedApplication(name: "Other")]
    store.savePins(pins)
    store.saveOrder(PinnedOrder(saved: ["2", "1"], pins: pins))
    let model = MixerModel(store: store, backend: hardware)
    precondition(model.apps.map(\.id) == ["2", "1"])
    await waitForMixer { model.outputInventoryKnown && model.canRetryCurrentRowIssue }
    let offline = model.apps[1]
    precondition(model.isOfflineFavorite(offline) && offline.processes.isEmpty)
    model.setVolume(for: offline, to: 35)
    model.toggleMute(for: offline)
    await waitForMixer { model.canRetryCurrentRowIssue }
    precondition(!model.needsConsent && !model.holdsAudioResources && hardware.opened.withLock { $0.isEmpty })
    await model.shutdown()

    let reopened = MixerModel(store: store, backend: hardware)
    await waitForMixer { reopened.outputInventoryKnown && reopened.canRetryCurrentRowIssue }
    precondition(reopened.apps.map(\.id) == ["2", "1"] && reopened.preference(offline).muted)
    precondition(reopened.preference(offline).volume == 35 && !reopened.holdsAudioResources)
    reopened.unpinSavedApp("2")
    reopened.toggleMute(for: offline)
    await waitForMixer { reopened.canRetryCurrentRowIssue }
    precondition(hardware.opened.withLock { $0.isEmpty })
    hardware.omitPlayer.withLock { $0 = false }
    reopened.retryAll()
    await waitForMixer { reopened.apps.first?.processes == [1] && hardware.lastApplicationGain.withLock { $0 == 0.35 } }
    precondition(reopened.apps.count == 1 && !reopened.isOfflineFavorite(offline))
    hardware.omitPlayer.withLock { $0 = true }
    reopened.retryAll()
    await waitForMixer { reopened.isOfflineFavorite(offline) && !reopened.holdsAudioResources }
    reopened.togglePinned(reopened.apps[0])
    precondition(reopened.apps.isEmpty && store.loadPins().pins.isEmpty)
    await reopened.shutdown()
    precondition(store.routes()["1"]?.volume == 35)
    print("PASS: offline favorites keep order, preset volume and mute, rejoin once and retain volume after removal")
}

@MainActor private func checkManualAppOrder() async {
    let suite = "local.mixglide.order." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MixerPreferencesStore(defaults: defaults)
    let hardware = TestHardware()
    let a = AudioApp(id: "a", name: "Player", processes: [1], active: true, sourceDevices: [9])
    let b = AudioApp(id: "b", name: "Player", processes: [2], active: true, sourceDevices: [9])
    let c = AudioApp(id: "c", name: "Console", processes: [3], active: true, sourceDevices: [9])
    hardware.inventory.withLock { $0 = [a, b] }
    store.enabled = false
    store.savePins(["x": PinnedApplication(name: "X"), "y": PinnedApplication(name: "Y")])
    store.saveOrder(PinnedOrder(saved: ["y", "x"], pins: store.loadPins().pins))
    let model = MixerModel(store: store, backend: hardware)
    await waitForMixer { model.apps.count == 4 }
    precondition(model.apps.map(\.id) == ["y", "x", "a", "b"])
    model.moveApp("a", relativeTo: "y", after: false, snapshot: model.apps)
    model.moveApp("a", relativeTo: "missing", after: false, snapshot: model.apps)
    precondition(!model.hasManualOrder && store.manualOrder.isEmpty)
    model.moveApp("y", relativeTo: "x", after: true, snapshot: model.apps)
    model.moveApp("b", relativeTo: "a", after: false, snapshot: model.apps)
    precondition(model.apps.map(\.id) == ["x", "y", "b", "a"] && model.hasManualOrder)
    precondition(!model.canUndoAudioChange && model.preferences.isEmpty)
    let savedOrder = store.manualOrder
    await model.shutdown()
    hardware.inventory.withLock { $0 = [a, c] }
    let reopened = MixerModel(store: store, backend: hardware)
    await waitForMixer { reopened.apps.count == 4 }
    precondition(reopened.apps.map(\.id) == ["x", "y", "a", "c"])
    hardware.inventory.withLock { $0 = [a, b, c] }
    reopened.retryAll()
    await waitForMixer { reopened.apps.count == 5 }
    precondition(reopened.apps.map(\.id) == ["x", "y", "b", "a", "c"])
    precondition(store.manualOrder == savedOrder, "Scans must not persist previously unseen apps")
    reopened.resetAppOrder()
    precondition(!reopened.hasManualOrder && store.manualOrder.isEmpty)
    precondition(reopened.apps.map(\.id) == ["y", "x", "c", "a", "b"])
    var order = ManualAppOrder()
    precondition(order.move("c", relativeTo: "a", after: false, rows: [b,c,a], pins: PinnedOrder(), snapshot: [a,b,c]))
    precondition(order.arrange([b,c,a], pins: PinnedOrder(), previous: []).map(\.id) == ["c","a","b"])
    await reopened.shutdown()
    precondition(hardware.opened.withLock { $0.isEmpty } && store.routes().isEmpty)
    print("PASS: manual order, group boundaries, offline pins, restart, returning and new apps, reset without audio changes")
}

@MainActor func checkMixerExperience() async {
    await checkManualAppOrder()
    await checkLiveMeterPreference()
    await checkManagedApps()
    await checkFavoriteBeforeConsent()
    await checkOfflineFavorites()
    let suite = "local.mixglide.experience." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MixerPreferencesStore(defaults: defaults)
    let hardware = TestHardware()
    hardware.sameName.withLock { $0 = true }
    let model = MixerModel(store: store, backend: hardware)
    await waitForMixer { model.outputInventoryKnown && model.apps.count == 1 }
    hardware.includeIdle.withLock { $0 = true }
    model.setScenesVisible(true)
    await waitForMixer { model.sceneAppList.others.map(\.id) == ["2"] }
    precondition(model.sceneAppList.primary.map(\.id) == ["1"])
    model.setScenesVisible(false)
    hardware.includeIdle.withLock { $0 = false }
    model.setScenesVisible(true)
    await waitForMixer { model.sceneAppList.others.isEmpty }
    precondition(!model.saveVolumeScene(name: "Unavailable", appIDs: ["2"]))
    model.setScenesVisible(false)
    print("PASS: scene list separates idle apps and rejects a departed selection")
    var peakUpdates = 0
    let subscription = model.meterPeaks.dropFirst().sink { _ in peakUpdates += 1 }
    for _ in 0..<100 {
        model.setMeterPanelVisible(true)
        model.setMeterPanelVisible(false)
    }
    subscription.cancel()
    precondition(peakUpdates == 0)
    print("PASS: 100 panel cycles with meters disabled publish no empty peak updates")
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
    await waitForMixer { model.recallOption(for: app)?.volume == 75 }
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
    await waitForMixer { model.defaultID == 10 }
    precondition(model.preference(app).volume == 46 && model.preference(app).outputUID == nil)
    await model.shutdown()
    let saved = store.deviceVolumes()
    precondition(saved.volume(app.id, uid: speaker.uid) == 75 && saved.volume(app.id, uid: headphones.uid) == 25)
    precondition(saved.volume("other", uid: speaker.uid) == nil && saved.volume(app.id, uid: "other") == nil)
    precondition(store.routes()[app.id]?.volume == 46)
    let reopened = MixerModel(store: store, backend: hardware)
    await waitForMixer { reopened.outputInventoryKnown }
    precondition(!reopened.showIntroduction && reopened.remembersVolume(for: app))
    for volume in 10...35 { reopened.setVolume(for: app, to: Double(volume)) }
    reopened.toggleMemory(for: app)
    precondition(store.deviceVolumes().entries.isEmpty)
    await reopened.shutdown()
    precondition(store.routes()[app.id]?.volume == 35)
    precondition(store.deviceVolumes().entries.isEmpty && hardware.starts.withLock { $0.isEmpty })
    let writer = MixerPreferenceWriter(store: store)
    let memory = DeviceVolumeMemory([app.id: [speaker.uid: 42]])
    writer.schedule(routes: [:], changedMemory: memory)
    let finalRoutes = [app.id: Preference(volume: 42, muted: true, name: app.name)]
    writer.schedule(routes: finalRoutes)
    await waitForMixer { store.routes() == finalRoutes && store.deviceVolumes() == memory }
    writer.schedule(routes: [:])
    writer.flush()
    precondition(store.routes().isEmpty && store.deviceVolumes() == memory)
    writer.saveMemoryNow(DeviceVolumeMemory())
    print("PASS: delayed edit then mute, immediate opt-out, rapid edits and final shutdown flush")
    // An inactive routed application has an informational detail. Each wheel tick on
    // the first app must leave the second row intact before AND after publication.
    let pair = TestHardware()
    pair.includeIdle.withLock { $0 = true }
    store.enabled = true
    store.saveRoutes(["2": Preference(volume: 71, outputUID: "speakers", name: "Idle")])
    store.savePins(["2": PinnedApplication(name: "Idle")])
    let mixer = MixerModel(store: store, backend: pair)
    await waitForMixer { mixer.outputInventoryKnown && mixer.apps.count == 2 && mixer.canRetryCurrentRowIssue }
    let first = mixer.apps.first { $0.id == "1" }!
    let idle = mixer.apps.first { $0.id == "2" }!
    let info = mixer.rowIssue(for: idle)
    guard case .status = info else { preconditionFailure("Expected an idle source detail: \(String(describing: info))") }
    let token = mixer.beginVolumeGesture(for: first)!
    var dropped = 0
    for tick in 1...12 {
        mixer.setVolume(for: first, to: Double(100 - tick * 2), gesture: token)
        if mixer.rowIssue(for: idle) != info { dropped += 1 }
        await waitForMixer { mixer.canRetryCurrentRowIssue }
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
    await waitForMixer { mixer.canRetryCurrentRowIssue }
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
    await waitForMixer { protectedMixer.outputInventoryKnown && protectedMixer.canRetryCurrentRowIssue }
    precondition(protectedMixer.apps.map(\.id) == ["1"])
    precondition(!protectedMixer.devices.contains { $0.uid == "MiRemoteV2ch_UID" })
    protectedMixer.setVolume(for: protectedMixer.apps[0], to: 62)
    await waitForMixer { protectedMixer.canRetryCurrentRowIssue && bridge.starts.withLock { !$0.isEmpty } }
    precondition(bridge.opened.withLock { $0 == [[1]] })
    let one = protectedMixer.apps[0]
    protectedMixer.togglePinned(one)
    protectedMixer.ignore(one)
    await waitForMixer { protectedMixer.canRetryCurrentRowIssue && bridge.closes.withLock { $0 == 1 } }
    protectedMixer.setVolume(for: one, to: 90)
    precondition(protectedMixer.apps.isEmpty && protectedMixer.sceneCandidates.isEmpty)
    precondition(protectedMixer.preference(one).volume == 62)
    await protectedMixer.shutdown()
    let restored = MixerModel(store: store, backend: bridge)
    await waitForMixer { restored.outputInventoryKnown && restored.canRetryCurrentRowIssue }
    precondition(restored.apps.isEmpty && restored.ignoredApps == ["1": "One"])
    precondition(bridge.opened.withLock { $0 == [[1]] })
    restored.restoreIgnoredApp("1")
    await waitForMixer { restored.canRetryCurrentRowIssue && restored.apps.count == 1 }
    precondition(restored.isPinned(one) && restored.preference(one).volume == 62)
    precondition(store.ignoredApps.isEmpty && bridge.opened.withLock { $0 == [[1], [1]] })
    bridge.discoveryFails.withLock { $0 = true }
    restored.retryAll()
    await waitForMixer { restored.globalError != nil }
    precondition(restored.apps.map(\.id) == ["1"] && restored.apps[0].processes.isEmpty)
    bridge.omitPlayer.withLock { $0 = true }
    bridge.discoveryFails.withLock { $0 = false }
    restored.retryAll()
    await waitForMixer { restored.globalError == nil && restored.isOfflineFavorite(one) }
    precondition(restored.apps.map(\.id) == ["1"] && restored.preference(one).volume == 62)
    bridge.omitPlayer.withLock { $0 = false }
    restored.retryAll()
    await waitForMixer { restored.apps.first?.processes == [1] }
    precondition(!restored.isOfflineFavorite(one) && restored.isPinned(one) && restored.preference(one).volume == 62)
    print("PASS: failed scan keeps identity, confirmed exit keeps favorite, relaunch restores live row")
    await restored.shutdown()
    var policy = AudioManagementPolicy()
    var mixed = other
    mixed.sourceDevices = [9, 105]
    policy.observe([mixed], devices: bridge.devices(), live: [3])
    precondition(policy.excludes(mixed.id) && policy.excludedProcesses == [3])
    policy.observe([], devices: bridge.devices(), live: [3])
    precondition(policy.excludes(mixed.id) && policy.excludedProcesses == [3])
    var incomplete = other
    incomplete.sourceDevicesKnown = false
    policy.observe([incomplete], devices: bridge.devices(), live: [3])
    precondition(policy.excludes(other.id))
    policy.observe([other], devices: bridge.devices(), live: [3])
    precondition(!policy.excludes(other.id) && policy.excludedProcesses.isEmpty)
    policy.ignored = [other.id]
    policy.observe([other], devices: bridge.devices(), live: [3])
    policy.observe([], devices: bridge.devices(), live: [3])
    precondition(policy.excludedProcesses == [3])
    policy.observe([], devices: bridge.devices(), live: [])
    precondition(policy.excludedProcesses.isEmpty)
    print("PASS: software master exclusions survive unreadable owners and expire on exit")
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
