import Foundation
import AppKit
import CoreAudio
import AudioToolbox
import Darwin
import Synchronization
import OSLog
import Security

struct HALFailure: LocalizedError {
    static var isolation: Self {
        Self(operation: L10n.text("Could not isolate app audio from the microphone"), code: RouteFailureInfo.isolationCode)
    }
    let operation: String; let code: OSStatus
    // Existing start errors carry a separate, permission-neutral reason for UI presentation.
    let presentationOperation: String?

    init(operation: String, code: OSStatus, presentationOperation: String? = nil) {
        self.operation = operation
        self.code = code
        self.presentationOperation = presentationOperation
    }
    var errorDescription: String? { L10n.text("%1$@: error %2$d (0x%3$@). Check System Audio Recording permission and the device, then retry manually.", operation, code, String(UInt32(bitPattern:code),radix:16)) }
}
func checked(_ code: OSStatus, _ operation: String) throws { if code != noErr { throw HALFailure(operation: operation, code: code) } }
struct CachedProcessOwner {
    let pid:pid_t
    let rawBundle:String
    let owner:(String,String,URL?)

    func matches(pid: pid_t, bundle: String) -> Bool {
        // A shared service can acquire a host or change it without a new HAL object.
        self.pid == pid && rawBundle == bundle && !bundle.hasPrefix("com.apple.WebKit.")
    }
}
extension OutputVolumeControl {
    var selector: AudioObjectPropertySelector {
        switch self {
        case .main: kAudioDevicePropertyVolumeScalar
        case .virtualMain: kAudioHardwareServiceDeviceProperty_VirtualMainVolume
        }
    }
}

enum HAL {
    // Core Audio's virtual main control preserves the balance of the preferred channels.
    static func canWriteVolume(_ object: AudioObjectID, control: OutputVolumeControl,
                               scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput) -> Bool {
        var property = address(control.selector, scope)
        var writable: DarwinBoolean = false
        return AudioObjectHasProperty(object, &property) &&
            AudioObjectIsPropertySettable(object, &property, &writable) == noErr && writable.boolValue
    }

    static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    static func value<T: BitwiseCopyable>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) throws -> T {
        var result = initial; var size = UInt32(MemoryLayout<T>.size); var a = address(selector, scope)
        try checked(AudioObjectGetPropertyData(id, &a, 0, nil, &size, &result), L10n.text("Read Core Audio property"))
        return result
    }
    static func ids(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) throws -> [AudioObjectID] {
        var a = address(selector, scope); var size: UInt32 = 0
        try checked(AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size), L10n.text("Read object list size"))
        guard size > 0 else { return [] }
        var result = [AudioObjectID](repeating: 0, count: Int(size)/MemoryLayout<AudioObjectID>.size)
        try result.withUnsafeMutableBytes { try checked(AudioObjectGetPropertyData(id, &a, 0, nil, &size, $0.baseAddress!), L10n.text("Read object list")) }
        return Array(result.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }
    static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> String {
        var a = address(selector); var result: Unmanaged<CFString>?; var size = UInt32(MemoryLayout.size(ofValue: result))
        try checked(AudioObjectGetPropertyData(id, &a, 0, nil, &size, &result), L10n.text("Read string property"))
        return result?.takeRetainedValue() as String? ?? ""
    }
    static func defaultOutput() -> AudioObjectID { (try? value(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0))) ?? 0 }
    static func ownAudioProcess() -> AudioObjectID? {
        var pid = getpid()
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }
    static func streamFormat(_ stream: AudioObjectID) throws -> AudioStreamBasicDescription { try value(stream, kAudioStreamPropertyVirtualFormat, AudioStreamBasicDescription()) }
    static func isFloat(_ f: AudioStreamBasicDescription) -> Bool { OutputProfile.isFloat(f) }
    static func sameFormat(_ a:AudioStreamBasicDescription,_ b:AudioStreamBasicDescription)->Bool {
        a.mSampleRate==b.mSampleRate && a.mFormatID==b.mFormatID && a.mFormatFlags==b.mFormatFlags &&
        a.mBytesPerPacket==b.mBytesPerPacket && a.mFramesPerPacket==b.mFramesPerPacket &&
        a.mBytesPerFrame==b.mBytesPerFrame && a.mChannelsPerFrame==b.mChannelsPerFrame && a.mBitsPerChannel==b.mBitsPerChannel
    }
    // A device element number is not a callback buffer offset. Disabled streams
    // retain NULL slots on duplex devices. Only accept nonstandard numbering
    // for one verified application tap with no other source of input.
    static func tapInputOffset(format: AudioStreamBasicDescription, start: UInt32,
                               channels: UInt32, verifiedSingleTap: Bool) throws -> UInt32 {
        guard isFloat(format), format.mChannelsPerFrame == 2, channels == 2,
              start == 1 || (start > 1 && start < UInt32.max && verifiedSingleTap) else {
            let details = "start=\(start) in=\(channels) tap=\(format.mChannelsPerFrame) Hz=\(format.mSampleRate) id=\(format.mFormatID) flags=\(format.mFormatFlags) bits=\(format.mBitsPerChannel) B/f=\(format.mBytesPerFrame) B/p=\(format.mBytesPerPacket) f/p=\(format.mFramesPerPacket) verified=\(verifiedSingleTap)"
            layoutLog.error("Rejected tap layout: \(details, privacy: .public)")
            throw HALFailure(operation: L10n.text("Unsupported tap buffer layout") + " (\(details))", code: -2)
        }
        if start != 1 {
            layoutLog.notice("Single stereo tap at device element \(start, privacy: .public), buffer offset 0")
        }
        return 0
    }

    private static let layoutLog = Logger(subsystem: "com.aruistar.mixglide", category: "TapLayout")

    static func configuredChannels(_ id:AudioObjectID,scope:AudioObjectPropertyScope) throws -> UInt32 {
        var a=address(kAudioDevicePropertyStreamConfiguration,scope); var size:UInt32=0
        try checked(AudioObjectGetPropertyDataSize(id,&a,0,nil,&size),L10n.text("Read stream configuration size"))
        guard size>=MemoryLayout<AudioBufferList>.size else { throw HALFailure(operation:L10n.text("Invalid stream configuration"),code:-10) }
        let memory=UnsafeMutableRawPointer.allocate(byteCount:Int(size),alignment:MemoryLayout<AudioBufferList>.alignment)
        defer { memory.deallocate() }
        try checked(AudioObjectGetPropertyData(id,&a,0,nil,&size,memory),L10n.text("Read stream configuration"))
        return UnsafeMutableAudioBufferListPointer(memory.assumingMemoryBound(to:AudioBufferList.self)).reduce(0) { $0+$1.mNumberChannels }
    }
    // Only inspect output metadata. Never request samples to determine eligibility.
    static func outputLayout(_ id: AudioObjectID, streams: [AudioObjectID]) throws
        -> (profile: OutputProfile, fingerprint: [UInt64]) {
        let inputs = try ids(id, kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput)
        guard inputs.count <= 1 else { return (.inputStreams, []) }
        let channels = try configuredChannels(id, scope: kAudioDevicePropertyScopeOutput)
        var fingerprint: [UInt64] = [UInt64(inputs.count), UInt64(channels)]
        let formats = try streams.map { stream -> (UInt32, AudioStreamBasicDescription) in
            let start = try value(stream, kAudioStreamPropertyStartingChannel, UInt32(0))
            let f = try streamFormat(stream)
            fingerprint += [UInt64(stream), UInt64(start), f.mSampleRate.bitPattern, UInt64(f.mFormatID),
                            UInt64(f.mFormatFlags), UInt64(f.mBytesPerFrame), UInt64(f.mFramesPerPacket),
                            UInt64(f.mBytesPerPacket), UInt64(f.mChannelsPerFrame), UInt64(f.mBitsPerChannel)]
            return (start, f)
        }
        if let input = inputs.first {
            guard formats.count == 1, channels == 2, formats[0].0 == 1,
                  let transport = try? value(id, kAudioDevicePropertyTransportType, UInt32(0)),
                  let physical = try? streamFormat(input),
                  OutputProfile.canIsolateMonoInput(transport: transport, physical: physical, output: formats[0].1),
                  try configuredChannels(id, scope: kAudioDevicePropertyScopeInput) == 1
            else { return (.inputStreams, []) }
            fingerprint += [UInt64(input), physical.mSampleRate.bitPattern, UInt64(physical.mFormatFlags)]
            return (.duplexCandidate, fingerprint)
        }
        return (.classify(inputCount: 0, configuredChannels: channels, streams: formats), fingerprint)
    }

    // A single known mono hardware stream and a single stereo tap are
    // distinguishable even when either appears first. Reject all other maps.
    static func isolatedTapIndex(physical: AudioStreamBasicDescription, expected: AudioStreamBasicDescription,
                                 formats: [AudioStreamBasicDescription], starts: [UInt32]) -> Int? {
        guard formats.count == 2, starts.count == 2, starts[0] == 1,
              physical.mChannelsPerFrame == 1, isFloat(physical),
              expected.mChannelsPerFrame == 2, isFloat(expected),
              let index = formats.firstIndex(where: { sameFormat($0, expected) }),
              sameFormat(formats[1-index], physical),
              starts[1] == 1 + formats[0].mChannelsPerFrame else { return nil }
        return index
    }

    static func tapUIDs(_ aggregate: AudioObjectID) throws -> [String] {
        var property = address(kAudioAggregateDevicePropertyTapList)
        var array: Unmanaged<CFArray>?
        var size = UInt32(MemoryLayout.size(ofValue: array))
        try checked(AudioObjectGetPropertyData(aggregate, &property, 0, nil, &size, &array),
                    L10n.text("Cannot uniquely identify the tap stream; this device is unsupported"))
        return array?.takeRetainedValue() as? [String] ?? []
    }

    static func devices() throws -> [OutputDevice] {
        try ids(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices).compactMap { id in
            guard let streams = try? ids(id, kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeOutput), !streams.isEmpty,
                  let uid = try? string(id, kAudioDevicePropertyDeviceUID), !uid.isEmpty, !AudioManagementPolicy.isMixerOutput(uid),
                  let transport = try? value(id, kAudioDevicePropertyTransportType, UInt32(0)), transport != kAudioDeviceTransportTypeAirPlay,
                  transport != kAudioDeviceTransportTypeAggregate,
                  (try? value(id, kAudioDevicePropertyDeviceIsAlive, UInt32(0))) == 1 else { return nil }
            let profile = (try? outputLayout(id, streams: streams).profile) ?? .unverified
            return OutputDevice(id: id, uid: uid, name: (try? string(id, kAudioObjectPropertyName)) ?? uid,
                                profile: profile, transport: transport)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    // Some sandboxed helpers have no NSRunningApplication. Ask Security for
    // that process's own code location only. An XPC service shared by several
    // possible hosts isn't proof that any one of them is the source.
    private static func codeURL(pid: pid_t) -> URL? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var path: CFURL?
        let attributes = [kSecGuestAttributePid as String: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess,
              let code, SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess,
              let staticCode, SecCodeCopyPath(staticCode, [], &path) == errSecSuccess else { return nil }
        return path as URL?
    }

    static func containingApp(_ url: URL) -> URL? {
        guard url.isFileURL else { return nil }
        let parts = url.standardizedFileURL.pathComponents
        guard let index = parts.indices.first(where: {
            parts[$0].hasSuffix(".app") && ($0 == parts.count - 1 || parts[$0 + 1] == "Contents")
        }) else { return nil }
        return URL(fileURLWithPath: NSString.path(withComponents: Array(parts[...index])), isDirectory: true)
    }

    // A shared XPC path, a matching device, or a running browser alone cannot
    // identify the client. Require two public observations of the same PID.
    static func confirmedWebHost(application: URL?, identifier: String?, code: URL?) -> URL? {
        guard let application, let identifier, !identifier.isEmpty,
              !identifier.hasPrefix("com.apple.WebKit."), application.pathExtension == "app",
              let code, code.pathExtension == "xpc", let outer = containingApp(code),
              outer.standardizedFileURL.path == application.standardizedFileURL.path,
              Bundle(url: outer)?.bundleIdentifier == identifier else { return nil }
        return outer
    }

    static func owner(pid: pid_t, fallback: String) -> (String, String, URL?) {
        let app = NSRunningApplication(processIdentifier: pid)
        if fallback.hasPrefix("com.apple.WebKit.") {
            if let app, app.activationPolicy == .regular, let id = app.bundleIdentifier,
               let host = confirmedWebHost(application: app.bundleURL, identifier: id, code: codeURL(pid: pid)),
               !app.isTerminated {
                return (id, app.localizedName ?? host.deletingPathExtension().lastPathComponent, host)
            }
            if let host = WebKitHost.resolve(pid) {
                return (host.id, host.name, host.url)
            }
            return (fallback + ".unresolved.\(pid)", L10n.text("WebKit audio process (owner unknown)"), nil)
        }
        if let location = app?.bundleURL ?? app?.executableURL ?? codeURL(pid: pid),
           let url = containingApp(location), let bundle = Bundle(url: url),
           let id = bundle.bundleIdentifier, !id.isEmpty,
           !AudioManagementPolicy.isProtectedApp(fallback) || id == fallback {
            let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? url.deletingPathExtension().lastPathComponent
            return (id, name, url)
        }
        if let app, !app.isTerminated, app.bundleIdentifier == fallback {
            return (fallback, app.localizedName ?? fallback, app.bundleURL)
        }
        return (fallback, fallback, nil)
    }

    static func apps() throws -> [AudioApp] {
        var cache: [AudioObjectID: CachedProcessOwner] = [:]
        var liveObjects: Set<AudioObjectID> = []
        return try apps(cache: &cache, liveObjects: &liveObjects)
    }
    static func apps(cache:inout [AudioObjectID:CachedProcessOwner], liveObjects:inout Set<AudioObjectID>) throws -> [AudioApp] {
        var groups: [String: AudioApp] = [:]
        let objects=try ids(AudioObjectID(kAudioObjectSystemObject),kAudioHardwarePropertyProcessObjectList)
        let valid=Set(objects); cache=cache.filter { valid.contains($0.key) }
        liveObjects = valid
        for object in objects {
            guard let pid = try? value(object, kAudioProcessPropertyPID, pid_t(0)), pid > 0, pid != getpid(),
                  let bundle = try? string(object, kAudioProcessPropertyBundleID), !bundle.isEmpty, !AudioManagementPolicy.isMixerApp(bundle) else { continue }
            let resolved:(String,String,URL?)
            if let old = cache[object], old.matches(pid: pid, bundle: bundle) {
                resolved = old.owner
            } else {
                resolved = owner(pid: pid, fallback: bundle)
                cache[object] = CachedProcessOwner(pid: pid, rawBundle: bundle, owner: resolved)
            }
            let (bid,name,url)=resolved
            guard !AudioManagementPolicy.isMixerApp(bid) else { continue }
            let active = (try? value(object, kAudioProcessPropertyIsRunningOutput, UInt32(0))) == 1
            let processDevices = try? ids(object, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeOutput)
            var row = groups[bid] ?? AudioApp(id: bid, name: name, url: url, processes: [], active: false, sourceDevices: [])
            row.processes.append(object); row.active = row.active || active
            if let processDevices {
                row.sourceDevices.formUnion(processDevices)
                if active && processDevices.isEmpty { row.sourceDevicesKnown = false }
            } else {
                row.sourceDevicesKnown = false
            }
            groups[bid] = row
        }
        return Array(groups.values)
    }
}
struct AudioApp: Identifiable, Equatable, Sendable {
    let id: String; var name: String; var url: URL?; var processes: [AudioObjectID]; var active: Bool; var sourceDevices: Set<AudioObjectID>
    var sourceDevicesKnown = true
    var hasResolvedOwner: Bool { !id.contains(".unresolved.") }
    var controllable: Bool { hasResolvedOwner && !AudioManagementPolicy.isProtectedApp(id) }
}
struct Preference: Codable, Equatable, Sendable {
    var volume: Double = 100; var muted = false; var outputUID: String?; var name: String; var appPath: String?
    var outputName: String?
    var customized: Bool { volume != 100 || muted || outputUID != nil }
    var gain: Float { muted ? 0 : Float(volume/100) }
}
extension Preference {
    mutating func resetVolume() {
        volume = 100
        muted = false
    }
}

func restoredRoutingPreferences(_ saved: [String: Preference]) -> [String: Preference] {
    saved.mapValues { preference in
        var normalized = preference
        normalized.volume = preference.volume.isFinite ? min(100, max(0, preference.volume)) : 100
        return normalized
    }.filter { $0.value.customized }
}

// Pin identity is the dictionary's Bundle ID, independent of route preferences.
struct PinnedApplication: Codable, Equatable {
    let name: String

    init(name: String) { self.name = name }
    init(_ app: AudioApp) { self.init(name: app.name) }
}

// Keep idle customized sources eligible for first-frame protection even
// when the panel no longer shows them. A saved preference is not a process.
func routingApps(_ discovered: [AudioApp], preferences: [String: Preference]) -> [AudioApp] {
    discovered.filter { $0.active || preferences[$0.id]?.customized == true }
}

func includeInactiveDiscovery(_ routedRows: [AudioApp], discovered: [AudioApp]) -> [AudioApp] {
    let ids = Set(routedRows.map(\.id))
    return routedRows + discovered.filter { !ids.contains($0.id) }
}

func shouldManageRoute(_ app: AudioApp, preference: Preference?) -> Bool {
    app.active && app.controllable && !app.processes.isEmpty && preference?.customized == true
}

// A known idle source may need muting before its first output notification.
func shouldHoldInactiveSource(_ app: AudioApp, preference: Preference?) -> Bool {
    guard !app.active, app.controllable, !app.processes.isEmpty, let preference else { return false }
    return preference.muted || preference.volume == 0 || preference.outputUID != nil
}

func diagnosticRouteIsUncertain(currentRevision: UInt64, appliedRevision: UInt64?, controllerUncertain: Bool) -> Bool {
    currentRevision != appliedRevision || controllerUncertain
}

enum MixGlideConsent: String, Encodable { case notAsked, declined, enabled }

// Collected only on an explicit Copy Diagnostics action. Never encode an
// OutputDevice, HAL object ID, process identifier or localized error string.
struct OutputDiagnostics: Encodable, Sendable, Equatable {
    let isDefault: Bool
    let transport: String
    let profile: String
    let inputChannels: UInt32?
    let outputChannels: UInt32?
    let sampleRateHz: UInt32?

    static func read(_ output: OutputDevice, defaultID: AudioObjectID) -> Self? {
        // Reject a mixed snapshot if the device switches profile mid-read.
        guard let first = sample(output, defaultID: defaultID),
              first == sample(output, defaultID: defaultID) else { return nil }
        return first
    }

    private static func sample(_ output: OutputDevice, defaultID: AudioObjectID) -> Self? {
        guard (try? HAL.string(output.id, kAudioDevicePropertyDeviceUID)) == output.uid,
              let streams = try? HAL.ids(output.id, kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeOutput),
              ((try? HAL.outputLayout(output.id, streams: streams).profile) ?? .unverified) == output.profile,
              HAL.defaultOutput() == defaultID else { return nil }
        let transport: String
        switch output.transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: transport = "bluetooth"
        case kAudioDeviceTransportTypeBuiltIn: transport = "builtIn"
        case kAudioDeviceTransportTypeUSB: transport = "usb"
        case kAudioDeviceTransportTypeVirtual: transport = "virtual"
        default: transport = "other"
        }
        let rate = try? HAL.value(output.id, kAudioDevicePropertyNominalSampleRate, Float64(0))
        return Self(isDefault: output.id == defaultID, transport: transport, profile: output.profile.rawValue,
                    inputChannels: try? HAL.configuredChannels(output.id, scope: kAudioDevicePropertyScopeInput),
                    outputChannels: try? HAL.configuredChannels(output.id, scope: kAudioDevicePropertyScopeOutput),
                    sampleRateHz: rate.flatMap { UInt32(exactly: $0.rounded()) })
    }
}

struct LocalDiagnostics: Encodable {
    let version: String
    let build: String
    let mixGlideConsent: MixGlideConsent
    let processingEnabled: Bool
    let visibleOutputCount: Int
    let renderingRouteCount: Int
    let explicitRouteCount: Int
    let waitingExplicitRouteCount: Int
    var routeStateUncertain: Bool
    // No public nonprompting query for the process-tap TCC setting is used.
    let systemAudioPermission = "unknown"
    var outputs: [OutputDiagnostics] = []
    var failures: [RouteFailureInfo] = []

    func clipboardText() -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        guard let data = try? encoder.encode(self) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

// Kept pure so missing-device behavior can be verified without touching audio hardware.
enum RouteDecision: Equatable, Sendable { case follow(AudioObjectID), explicit(AudioObjectID), wait }
func decideRoute(_ pref: Preference, devices: [OutputDevice], defaultID: AudioObjectID) -> RouteDecision {
    if let uid = pref.outputUID {
        return devices.first(where: { $0.uid == uid && $0.profile.allowsRouting }).map { .explicit($0.id) } ?? .wait
    }
    return devices.contains(where: { $0.id == defaultID && $0.profile.allowsRouting }) ? .follow(defaultID) : .wait
}

// Attempt source suppression and output cleanup independently. Cleanup failure
// wins because it requires the controller to quarantine the retained resources.
func holdRoute(fence: () -> Void, muteSource: () throws -> Void, stopOutput: () throws -> Void) throws {
    fence()
    let muteResult = Result { try muteSource() }
    try stopOutput()
    try muteResult.get()
}

func audioStartFailure(_ code: OSStatus) -> HALFailure {
    HALFailure(operation: L10n.text("Audio could not start. If you denied System Audio Recording, allow MixGlide in System Settings, then reopen it"), code: code,
               presentationOperation: L10n.text("Audio could not start"))
}

// Shared only by the UI and control actor. Never accessed by the IO callback.
final class RouteRevision: Sendable {
    private let latest = Mutex<UInt64>(0)

    func advance() -> UInt64 {
        latest.withLock { value in
            value += 1
            return value
        }
    }

    @discardableResult
    func commit(_ revision: UInt64, _ action: () -> Void) -> Bool {
        latest.withLock { value in
            guard value == revision else { return false }
            action()
            return true
        }
    }

    func isCurrent(_ revision: UInt64) -> Bool { commit(revision) {} }

    func finishPreparation(_ revision: UInt64, activate: () -> Void,
                           discard: () throws -> Void) rethrows -> Bool {
        if commit(revision, activate) { return true }
        try discard()
        return false
    }
}

// HAL can enumerate a process before its PID or bundle ID is readable.
func retainUnresolvedTap(enabled: Bool, preference: Preference?,
                         tracked: [AudioObjectID], live: Set<AudioObjectID>?) -> Bool {
    guard enabled, preference?.customized == true else { return false }
    guard let live else { return true }
    return tracked.contains { live.contains($0) }
}

final class TapSession {
    private(set) var processes: [AudioObjectID]
    private(set) var tap: AudioObjectID = 0
    private(set) var aggregate: AudioObjectID = 0
    private var io: AudioDeviceIOProcID?
    private var startAttempted = false
    private var uncertainStop = false
    private var render: OpaquePointer?
    private var meterRate: Double = 0
    private var description: CATapDescription
    private let scopedOutputUID: String?
    private(set) var outputID: AudioObjectID = 0
    private(set) var outputUID: String?
    private(set) var sourceMuteRequested = false
    private(set) var cleanupError: HALFailure?
    var isolation: RouteIsolation?
    private var duplexUID: String?
    var isolationFailed: Bool { render.map { AMIsolationFailed($0) } ?? false }
    var callbacks: UInt64 { render.map { AMCallbacks($0) } ?? 0 }
    var renderedFrames: UInt64 { render.map { AMRenderedFrames($0) } ?? 0 }
    var nonzeroFrames: UInt64 { render.map { AMNonzeroFrames($0) } ?? 0 }
    convenience init(processes: [AudioObjectID], monitoringOnly: Bool = false) throws {
        let description = CATapDescription(stereoMixdownOfProcesses: processes.sorted())
        description.muteBehavior = monitoringOnly ? .unmuted : .mutedWhenTapped
        try self.init(processes: processes, description: description, scopedOutputUID: nil)
    }
    convenience init(excluding processes: [AudioObjectID], outputUID: String) throws {
        let description = CATapDescription()
        description.processes = processes.sorted()
        description.isExclusive = true
        description.deviceUID = outputUID
        description.stream = 0
        description.muteBehavior = .unmuted
        try self.init(processes: processes, description: description, scopedOutputUID: outputUID)
    }
    private init(processes: [AudioObjectID], description: CATapDescription, scopedOutputUID: String?) throws {
        self.processes = processes.sorted()
        self.description = description
        self.scopedOutputUID = scopedOutputUID
        description.name="MixGlide private process tap"; description.isPrivate=true
        try checked(AudioHardwareCreateProcessTap(description,&tap),L10n.text("Create process tap"))
    }
    func activateSoftwareOutput() throws {
        precondition(scopedOutputUID != nil && outputID != 0)
        try verifySoftwareScope(processes: processes, muteBehavior: .unmuted)
        description.muteBehavior = .mutedWhenTapped
        try setDescription()
        try verifySoftwareScope(processes: processes, muteBehavior: .mutedWhenTapped)
    }
    func startMonitoring() throws {
        precondition(description.muteBehavior == .unmuted && aggregate == 0)
        let uid = try HAL.string(tap, kAudioTapPropertyUID)
        let dictionary: [String: Any] = [
            kAudioAggregateDeviceUIDKey: "\(AudioManagementPolicy.aggregatePrefix)\(UUID().uuidString)",
            kAudioAggregateDeviceNameKey: "MixGlide level meter",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: uid]],
            kAudioAggregateDeviceTapAutoStartKey: true
        ]
        try checked(AudioHardwareCreateAggregateDevice(dictionary as CFDictionary, &aggregate),
                    L10n.text("Create private aggregate device"))

        // This aggregate contains only the tap. There is no hardware input or output in it.
        let streams = try HAL.ids(aggregate, kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput)
        let tapFormat = try HAL.value(tap, kAudioTapPropertyFormat, AudioStreamBasicDescription())
        guard streams.count == 1, HAL.isFloat(tapFormat), tapFormat.mChannelsPerFrame == 2,
              try HAL.sameFormat(HAL.streamFormat(streams[0]), tapFormat),
              try HAL.value(streams[0], kAudioStreamPropertyStartingChannel, UInt32(0)) == 1,
              try HAL.configuredChannels(aggregate, scope: kAudioDevicePropertyScopeInput) == 2,
              try HAL.ids(aggregate, kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeOutput).isEmpty,
              try HAL.ids(aggregate, kAudioAggregateDevicePropertyActiveSubDeviceList).isEmpty else {
            throw HALFailure(operation: L10n.text("Unsupported tap buffer layout"), code: -2)
        }
        guard let state = AMCreate(Float(tapFormat.mSampleRate), 0) else {
            throw HALFailure(operation: L10n.text("Cannot create lock-free render state"), code: -5)
        }
        meterRate = tapFormat.mSampleRate
        render = state
        try checked(AMRegisterMonitor(aggregate, state, &io), L10n.text("Register audio IO callback"))
        guard let io else { throw HALFailure(operation: L10n.text("Audio IO callback is unavailable"), code: -6) }
        startAttempted = true
        let status = AudioDeviceStart(aggregate, io)
        guard status == noErr else { throw audioStartFailure(status) }
    }
    func setMetering(_ enabled: Bool) {
        if let render { AMSetMetering(render, enabled) }
    }
    func takeSpectrum(enabled: Bool) -> SpectrumWindow? {
        guard let render else { return nil }
        AMSetSpectrum(render, enabled)
        guard enabled else { return nil }
        let count = SpectrumWindow.size(for: meterRate)
        var left = [Float](repeating: 0, count: count)
        var right = [Float](repeating: 0, count: count)
        guard AMReadSpectrum(render, &left, &right, UInt32(count)) else { return nil }
        return SpectrumWindow(rate: meterRate, left: left, right: right)
    }
    func takeInputPeak() -> Float? {
        guard let render else { return nil }
        let peak = AMTakeInputPeak(render)
        return peak >= 0 ? min(peak, 1) : nil
    }
    private func setDescription() throws {
        var a=HAL.address(kAudioTapPropertyDescription)
        var object=Unmanaged.passUnretained(description).toOpaque()
        try checked(AudioObjectSetPropertyData(tap,&a,0,nil,UInt32(MemoryLayout.size(ofValue:object)),&object),L10n.text("Update process tap"))
    }
    private func verifySoftwareScope(processes: [AudioObjectID], muteBehavior: CATapMuteBehavior) throws {
        guard let scopedOutputUID else { return }
        var address = HAL.address(kAudioTapPropertyDescription)
        var value: Unmanaged<CATapDescription>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        try checked(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &value), L10n.text("Read Core Audio property"))
        guard let actual = value?.takeRetainedValue(), actual.deviceUID == scopedOutputUID, actual.stream == 0,
              actual.isPrivate, actual.isExclusive, actual.processes.sorted() == processes,
              actual.muteBehavior == muteBehavior else {
            throw HALFailure(operation: L10n.text("Could not verify the software volume capture scope"), code: -34)
        }
    }
    func updateProcesses(_ ids:[AudioObjectID]) throws {
        let next=ids.sorted(); guard next != processes else { return }
        description.processes=next
        do { try setDescription() }
        catch {
            // A subsequent mute request reuses this description. Never let it
            // silently retry a rejected change to the process list.
            description.processes = processes
            throw error
        }
        try verifySoftwareScope(processes: next, muteBehavior: description.muteBehavior)
        processes=next
    }
    func requestSourceMute() throws {
        description.muteBehavior = .muted
        try setDescription(); sourceMuteRequested=true
    }
    func start(output:OutputDevice) throws {
        precondition(scopedOutputUID == nil || scopedOutputUID == output.uid)
        guard stopOutput() else { throw cleanupError! }
        do {
            if output.profile == .duplexCandidate, isolation?.allows(output.uid) == false {
                throw HALFailure.isolation
            }
            try verifySoftwareScope(processes: processes, muteBehavior: .unmuted)
            try validateOutput(output)
            let uid=try HAL.string(tap,kAudioTapPropertyUID)
            let dictionary:[String:Any]=[
                kAudioAggregateDeviceUIDKey:"\(AudioManagementPolicy.aggregatePrefix)\(UUID().uuidString)",
                kAudioAggregateDeviceNameKey:"MixGlide · \(output.name)",
                kAudioAggregateDeviceIsPrivateKey:true,
                kAudioAggregateDeviceIsStackedKey:false,
                kAudioAggregateDeviceMainSubDeviceKey:output.uid,
                kAudioAggregateDeviceSubDeviceListKey:[[kAudioSubDeviceUIDKey:output.uid]],
                kAudioAggregateDeviceTapListKey:[[kAudioSubTapUIDKey:uid,kAudioSubTapDriftCompensationKey:true]],
                kAudioAggregateDeviceTapAutoStartKey:true
            ]
            try checked(AudioHardwareCreateAggregateDevice(dictionary as CFDictionary,&aggregate),L10n.text("Create private aggregate device"))
            let inputs=try HAL.ids(aggregate,kAudioDevicePropertyStreams,scope:kAudioDevicePropertyScopeInput)
            let outputs=try HAL.ids(aggregate,kAudioDevicePropertyStreams,scope:kAudioDevicePropertyScopeOutput)
            let expected=try HAL.value(tap,kAudioTapPropertyFormat,AudioStreamBasicDescription())
            let formats=try inputs.map { try HAL.streamFormat($0) }
            let candidates=formats.indices.filter { HAL.sameFormat(formats[$0],expected) }
            let duplex = output.profile == .duplexCandidate
            guard inputs.count == (duplex ? 2 : 1), candidates.count == 1, let index = candidates.first, !outputs.isEmpty else {
                throw HALFailure(operation:L10n.text("Cannot uniquely identify the tap stream; this device is unsupported"),code:-1)
            }
            let tapFormat=formats[index]
            let start:UInt32=try HAL.value(inputs[index],kAudioStreamPropertyStartingChannel,UInt32(0))
            let inputChannels = try HAL.configuredChannels(aggregate, scope: kAudioDevicePropertyScopeInput)
            var verifiedSingleTap = false
            if duplex {
                try verifyDuplex(output, inputs: inputs, index: index, expected: expected, uid: uid)
            } else if start != 1 && scopedOutputUID == nil {
                // The private aggregate was created with exactly our own tap.
                // Require its active sub-tap and the sole output-only device.
                let taps = try HAL.ids(aggregate, kAudioAggregateDevicePropertySubTapList)
                let active = try HAL.ids(aggregate, kAudioAggregateDevicePropertyActiveSubDeviceList)
                verifiedSingleTap = taps.count == 1 && taps.first != kAudioObjectUnknown && active == [output.id]
            }
            let offset: UInt32 = duplex ? UInt32(index) : try HAL.tapInputOffset(format: tapFormat, start: start,
                                                channels: inputChannels, verifiedSingleTap: verifiedSingleTap)
            var outputChannels:UInt32=0
            for stream in outputs {
                let f=try HAL.streamFormat(stream)
                let start:UInt32=try HAL.value(stream,kAudioStreamPropertyStartingChannel,UInt32(0))
                guard HAL.isFloat(f),abs(f.mSampleRate-tapFormat.mSampleRate)<1,start==outputChannels+1 else {
                    throw HALFailure(operation:L10n.text("Only packed native Float32 stereo at one sample rate is supported; device formats are not changed"),code:-3)
                }
                outputChannels += f.mChannelsPerFrame
            }
            guard outputChannels==2,try HAL.configuredChannels(aggregate,scope:kAudioDevicePropertyScopeOutput)==2 else {
                throw HALFailure(operation:L10n.text("Only stereo output is supported"),code:-4)
            }
            guard let state=AMCreate(Float(tapFormat.mSampleRate),offset) else { throw HALFailure(operation:L10n.text("Cannot create lock-free render state"),code:-5) }
            meterRate = tapFormat.mSampleRate
            render=state
            if duplex {
                duplexUID = output.uid
                AMRequireDisabledMonoInput(state, (tapFormat.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0)
            }
            try checked(AMRegister(aggregate,state,&io),L10n.text("Register audio IO callback"))
            guard let io else { throw HALFailure(operation:L10n.text("Audio IO callback is unavailable"),code:-6) }
            try checked(AMEnableTapInputOnly(aggregate,io,UInt32(index)),L10n.text("Disable physical input streams"))
            if duplex {
                try verifyDuplex(output, inputs: inputs, index: index, expected: expected, uid: uid, proc: io)
            }
            try validateOutput(output)
            let activeDevices = try HAL.ids(aggregate, kAudioAggregateDevicePropertyActiveSubDeviceList)
            guard activeDevices == [output.id] else {
                throw HALFailure(operation:L10n.text("Aggregate output does not match the selected device"),code:-33)
            }
            startAttempted = true
            let startStatus = AudioDeviceStart(aggregate,io)
            guard startStatus == noErr else { throw audioStartFailure(startStatus) }
            if duplex {
                try verifyDuplex(output, inputs: inputs, index: index, expected: expected, uid: uid, proc: io)
            }
            if scopedOutputUID == nil { try requestSourceMute() }
            outputID=output.id
            outputUID=output.uid
        } catch {
            // The controller reads cleanupError separately to quarantine the session.
            // Keep the start error so its permission guidance still reaches the row.
            _ = stopOutput()
            throw error
        }
    }
    private func verifyDuplex(_ output: OutputDevice, inputs: [AudioObjectID], index: Int,
                              expected: AudioStreamBasicDescription, uid: String,
                              proc: AudioDeviceIOProcID? = nil) throws {
        let scope = kAudioDevicePropertyScopeInput
        let hardware = try HAL.ids(output.id, kAudioDevicePropertyStreams, scope: scope)
        let taps = try HAL.ids(aggregate, kAudioAggregateDevicePropertySubTapList)
        guard scopedOutputUID == nil, hardware.count == 1,
              taps.count == 1, taps[0] != kAudioObjectUnknown,
              try HAL.tapUIDs(aggregate) == [uid],
              try HAL.ids(aggregate, kAudioAggregateDevicePropertyActiveSubDeviceList) == [output.id],
              try HAL.ids(aggregate, kAudioDevicePropertyStreams, scope: scope) == inputs,
              try HAL.configuredChannels(aggregate, scope: scope) == 3,
              try HAL.isolatedTapIndex(physical: HAL.streamFormat(hardware[0]), expected: expected,
                                       formats: inputs.map(HAL.streamFormat),
                                       starts: inputs.map { try HAL.value($0, kAudioStreamPropertyStartingChannel, UInt32(0)) }) == index,
              proc.map({ AMVerifyTapInputOnly(aggregate, $0, UInt32(index)) }) ?? true else {
            throw HALFailure.isolation
        }
    }

    private func validateOutput(_ output: OutputDevice) throws {
        guard try HAL.string(output.id, kAudioDevicePropertyDeviceUID) == output.uid,
              try HAL.value(output.id, kAudioDevicePropertyDeviceIsAlive, UInt32(0)) == 1 else {
            throw HALFailure(operation:L10n.text("Output identity changed before audio start"),code:-32)
        }
        if output.profile == .duplexCandidate, scopedOutputUID == nil {
            _ = try CoreAudioRouteBackend().fingerprint(output)
            return
        }
        guard try HAL.ids(output.id, kAudioDevicePropertyStreams, scope:kAudioDevicePropertyScopeInput).isEmpty else {
            throw HALFailure(operation:L10n.text("Outputs with physical input streams are unsupported until tap stream identity is verified"),code:-30)
        }
    }

    func silenceOutput() {
        if let render { AMFenceOutput(render) }
    }

    func setGain(_ gain:Float) { if let render { AMSetGain(render,gain) } }
    func hold() throws {
        try holdRoute(fence: silenceOutput, muteSource: {
            if !sourceMuteRequested { try requestSourceMute() }
        }, stopOutput: {
            guard stopOutput() else { throw cleanupError! }
        })
    }
    @discardableResult private func stopOutput()->Bool {
        silenceOutput()
        guard !uncertainStop else { return false }
        cleanupError=nil
        if aggregate != 0,let io {
            // Stop is requested first. Unregister success is the ownership boundary for freeing C state.
            let stopStatus = startAttempted ? AudioDeviceStop(aggregate,io) : noErr
            let unregisterStatus=AudioDeviceDestroyIOProcID(aggregate,io)
            guard unregisterStatus==noErr else {
                cleanupError=HALFailure(operation:L10n.text("Cannot unregister audio callback; keep its memory alive until process exit"),code:unregisterStatus)
                return false
            }
            self.io=nil
            if stopStatus != noErr {
                // HAL does not document a quiescence guarantee after a failed Stop.
                uncertainStop = true
                cleanupError=HALFailure(operation:L10n.text("Audio stop could not be confirmed; its callback memory is retained"),code:stopStatus)
                return false
            }
            startAttempted = false
        }
        if let render {
            guard AMInFlight(render)==0 else {
                cleanupError=HALFailure(operation:L10n.text("An audio callback is still finishing; its memory is retained"),code:-31)
                return false
            }
            // A fault can arrive after the controller's last poll. Read it
            // after quiescence, before freeing the only evidence of the fault.
            if let duplexUID, AMIsolationFailed(render) { isolation?.block(duplexUID) }
            duplexUID = nil
            AMDestroy(render); self.render=nil
        }
        if aggregate != 0 {
            let result=AudioHardwareDestroyAggregateDevice(aggregate)
            guard result==noErr else { cleanupError=HALFailure(operation:L10n.text("Cannot destroy private aggregate device"),code:result); return false }
            aggregate=0
        }
        outputID=0; outputUID=nil; return true
    }
    @discardableResult func close()->Bool {
        if scopedOutputUID != nil, tap != 0, description.muteBehavior != .unmuted {
            silenceOutput()
            let previous = description.muteBehavior
            description.muteBehavior = .unmuted
            do { try setDescription() }
            catch { description.muteBehavior = previous }
        }
        guard stopOutput() else { return false }
        if tap != 0 {
            let result=AudioHardwareDestroyProcessTap(tap)
            guard result==noErr else { cleanupError=HALFailure(operation:L10n.text("Cannot destroy process tap"),code:result); return false }
            tap=0
        }
        return true
    }
    deinit {
        // If HAL cannot unregister, deliberately retain the calloc state; a surviving C callback
        // has no reference to this Swift object. The private resources die with this process.
        _=close()
    }
}
