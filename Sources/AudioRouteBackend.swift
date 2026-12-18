import CoreAudio

/// Synchronous on the control actor. Never used by the realtime callback.
protocol AudioRouteBackend: Sendable {
    func devices() throws -> [OutputDevice]
    func defaultOutput() -> AudioObjectID
    func apps(cache: inout [AudioObjectID: CachedProcessOwner], liveObjects: inout Set<AudioObjectID>) throws -> [AudioApp]
    func fingerprint(_ output: OutputDevice) throws -> [UInt64]
    func openApplicationTap(processes: [AudioObjectID]) throws -> any ApplicationAudioSession
}

struct CoreAudioRouteBackend: AudioRouteBackend {
    func devices() throws -> [OutputDevice] { try HAL.devices() }
    func defaultOutput() -> AudioObjectID { HAL.defaultOutput() }
    func apps(cache: inout [AudioObjectID: CachedProcessOwner], liveObjects: inout Set<AudioObjectID>) throws -> [AudioApp] {
        try HAL.apps(cache: &cache, liveObjects: &liveObjects)
    }

    func openApplicationTap(processes: [AudioObjectID]) throws -> any ApplicationAudioSession {
        try TapSession(processes: processes)
    }

    func fingerprint(_ output:OutputDevice) throws->[UInt64] {
        guard try HAL.string(output.id, kAudioDevicePropertyDeviceUID) == output.uid,
              try HAL.value(output.id, kAudioDevicePropertyDeviceIsAlive, UInt32(0)) == 1 else {
            throw HALFailure(operation:L10n.text("Output identity changed before audio start"),code:-32)
        }
        let streams = try HAL.ids(output.id, kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeOutput)
        let layout = try HAL.outputLayout(output.id, streams: streams)
        guard layout.profile.allowsRouting, layout.profile == output.profile else {
            throw HALFailure(operation: layout.profile.reason ?? L10n.text("Invalid stream configuration"), code: -30)
        }
        return layout.fingerprint
    }
}

protocol MeterSource: AnyObject {
    func takeInputPeak() -> Float?
    func takeSpectrum(enabled: Bool) -> SpectrumWindow?
}

// Accessed only by AudioController and its synchronous session methods.
// Survives a session being torn down, including during sleep or a failed scan.
final class RouteIsolation {
    private var blocked = Set<String>()
    func block(_ uid: String) { blocked.insert(uid) }
    func allows(_ uid: String) -> Bool { !blocked.contains(uid) }
    func retry() { blocked.removeAll() }
}

/// Application sessions stay on AudioController. Monitoring and software master
/// taps have different lifecycles and are deliberately outside this interface.
protocol ApplicationAudioSession: MeterSource {
    var isolation: RouteIsolation? { get set }
    var isolationFailed: Bool { get }
    var processes: [AudioObjectID] { get }
    var sourceMuteRequested: Bool { get }
    var outputID: AudioObjectID { get }
    var outputUID: String? { get }
    var renderedFrames: UInt64 { get }
    var cleanupError: HALFailure? { get }
    func updateProcesses(_ ids: [AudioObjectID]) throws
    func requestSourceMute() throws
    func start(output: OutputDevice) throws
    func setGain(_ gain: Float)
    func hold() throws
    func silenceOutput()
    func close() -> Bool
    func setMetering(_ enabled: Bool)
}

/// Read-only level monitors never control gain, output or source mute.
protocol MeterSession: MeterSource {
    var processes: [AudioObjectID] { get }
    func startMonitoring() throws
    func close() -> Bool
}

/// Device-wide volume must verify a signal from its own exclusion tap before
/// muting any original playback. Keep this separate from application taps.
protocol SoftwareAudioSession: AnyObject {
    var processes: [AudioObjectID] { get }
    var outputID: AudioObjectID { get }
    var renderedFrames: UInt64 { get }
    var nonzeroFrames: UInt64 { get }
    func start(output: OutputDevice) throws
    func updateProcesses(_ ids: [AudioObjectID]) throws
    func activateSoftwareOutput() throws
    func setGain(_ gain: Float)
    func close() -> Bool
}

protocol SoftwareOutputBackend: Sendable {
    func supportsSoftwareOutput(_ output: OutputDevice) throws -> Bool
    func ownAudioProcess() -> AudioObjectID?
    func openSoftwareTap(excluding: [AudioObjectID], outputUID: String) throws -> any SoftwareAudioSession
}

extension CoreAudioRouteBackend: SoftwareOutputBackend {
    func supportsSoftwareOutput(_ output: OutputDevice) throws -> Bool {
        // A temporary read failure must not activate software volume over a hardware control.
        guard !OutputVolumeControl.allCases.contains(where: { HAL.canWriteVolume(output.id, control: $0) }) else {
            return false
        }
        let streams = try HAL.ids(output.id, kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeOutput)
        guard streams.count == 1, let stream = streams.first else { return false }
        return try HAL.streamFormat(stream).mChannelsPerFrame == 2
    }
    func ownAudioProcess() -> AudioObjectID? { HAL.ownAudioProcess() }
    func openSoftwareTap(excluding: [AudioObjectID], outputUID: String) throws -> any SoftwareAudioSession {
        try TapSession(excluding: excluding, outputUID: outputUID)
    }
}

extension TapSession: ApplicationAudioSession, MeterSession, SoftwareAudioSession {}
