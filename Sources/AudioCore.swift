import Foundation
import AppKit
import CoreAudio
import Darwin
import Synchronization

struct HALFailure: LocalizedError {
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
}
enum HAL {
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
    static func streamFormat(_ stream: AudioObjectID) throws -> AudioStreamBasicDescription { try value(stream, kAudioStreamPropertyVirtualFormat, AudioStreamBasicDescription()) }
    static func isFloat(_ f: AudioStreamBasicDescription) -> Bool {
        f.mFormatID == kAudioFormatLinearPCM && (f.mFormatFlags & kAudioFormatFlagIsFloat) != 0 &&
        (f.mFormatFlags & kAudioFormatFlagIsBigEndian) == 0 && (f.mFormatFlags & kAudioFormatFlagIsPacked) != 0 &&
        f.mBitsPerChannel == 32 && f.mSampleRate > 0 && f.mChannelsPerFrame > 0 && f.mFramesPerPacket == 1 &&
        f.mBytesPerFrame == 4 * ((f.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0 ? 1:f.mChannelsPerFrame) &&
        f.mBytesPerPacket == f.mBytesPerFrame
    }
    static func sameFormat(_ a:AudioStreamBasicDescription,_ b:AudioStreamBasicDescription)->Bool {
        a.mSampleRate==b.mSampleRate && a.mFormatID==b.mFormatID && a.mFormatFlags==b.mFormatFlags &&
        a.mBytesPerPacket==b.mBytesPerPacket && a.mFramesPerPacket==b.mFramesPerPacket &&
        a.mBytesPerFrame==b.mBytesPerFrame && a.mChannelsPerFrame==b.mChannelsPerFrame && a.mBitsPerChannel==b.mBitsPerChannel
    }
    static func configuredChannels(_ id:AudioObjectID,scope:AudioObjectPropertyScope) throws -> UInt32 {
        var a=address(kAudioDevicePropertyStreamConfiguration,scope); var size:UInt32=0
        try checked(AudioObjectGetPropertyDataSize(id,&a,0,nil,&size),L10n.text("Read stream configuration size"))
        guard size>=MemoryLayout<AudioBufferList>.size else { throw HALFailure(operation:L10n.text("Invalid stream configuration"),code:-10) }
        let memory=UnsafeMutableRawPointer.allocate(byteCount:Int(size),alignment:MemoryLayout<AudioBufferList>.alignment)
        defer { memory.deallocate() }
        try checked(AudioObjectGetPropertyData(id,&a,0,nil,&size,memory),L10n.text("Read stream configuration"))
        return UnsafeMutableAudioBufferListPointer(memory.assumingMemoryBound(to:AudioBufferList.self)).reduce(0) { $0+$1.mNumberChannels }
    }
    static func devices() throws -> [OutputDevice] {
        try ids(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices).compactMap { id in
            guard let streams = try? ids(id, kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeOutput), !streams.isEmpty,
                  let uid = try? string(id, kAudioDevicePropertyDeviceUID), !uid.hasPrefix("local.appmixer."),
                  let transport = try? value(id, kAudioDevicePropertyTransportType, UInt32(0)), transport != kAudioDeviceTransportTypeAirPlay,
                  transport != kAudioDeviceTransportTypeAggregate,
                  (try? value(id, kAudioDevicePropertyDeviceIsAlive, UInt32(0))) == 1 else { return nil }
            let inputs = try? ids(id,kAudioDevicePropertyStreams,scope:kAudioDevicePropertyScopeInput)
            // Treat an unverified input layout as unavailable until a later scan.
            return OutputDevice(id:id,uid:uid,name:(try? string(id,kAudioObjectPropertyName)) ?? uid,
                                hasPhysicalInput: inputs?.isEmpty != true)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    static func owner(pid: pid_t, fallback: String) -> (String, String, URL?) {
        var current = pid
        for _ in 0..<10 {
            let running = NSRunningApplication(processIdentifier: current)
            var path = [CChar](repeating: 0, count: 4096)
            let length = proc_pidpath(current, &path, UInt32(path.count))
            if length > 0 {
                let url = URL(fileURLWithPath: String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern:$0) },as:UTF8.self))
                // The first .app is the enclosing browser, rather than its nested helper .app.
                if let index = url.pathComponents.firstIndex(where: { $0.hasSuffix(".app") }) {
                    let appURL = URL(fileURLWithPath: NSString.path(withComponents: Array(url.pathComponents.prefix(index+1))))
                    if let bundle = Bundle(url: appURL), let bid = bundle.bundleIdentifier {
                        let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? appURL.deletingPathExtension().lastPathComponent
                        return (bid, name, appURL)
                    }
                }
            }
            if let app = running, app.activationPolicy == .regular, let bid = app.bundleIdentifier { return (bid, app.localizedName ?? bid, app.bundleURL) }
            var info = proc_bsdinfo()
            let bytes = proc_pidinfo(current, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
            guard bytes > 0, info.pbi_ppid > 1, pid_t(info.pbi_ppid) != current else { break }
            current = pid_t(info.pbi_ppid)
        }
        if fallback.hasPrefix("com.apple.WebKit.") { return (fallback + ".unresolved.\(pid)", L10n.text("WebKit audio process (owner unknown)"), nil) }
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
            guard let pid = try? value(object, kAudioProcessPropertyPID, pid_t(0)), pid != getpid(),
                  let bundle = try? string(object, kAudioProcessPropertyBundleID), !bundle.isEmpty, bundle != "local.appmixer.prototype" else { continue }
            let resolved:(String,String,URL?)
            if let old=cache[object],old.pid==pid,old.rawBundle==bundle { resolved=old.owner }
            else { resolved=owner(pid:pid,fallback:bundle); cache[object]=CachedProcessOwner(pid:pid,rawBundle:bundle,owner:resolved) }
            let (bid,name,url)=resolved
            let active = (try? value(object, kAudioProcessPropertyIsRunningOutput, UInt32(0))) == 1
            let processDevices = (try? ids(object, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeOutput)) ?? []
            var row = groups[bid] ?? AudioApp(id: bid, name: name, url: url, processes: [], active: false, sourceDevices: [])
            row.processes.append(object); row.active = row.active || active
            row.sourceDevices.formUnion(processDevices)
            groups[bid] = row
        }
        return Array(groups.values)
    }
}
struct OutputDevice: Identifiable, Equatable, Sendable { let id: AudioObjectID; let uid: String; let name: String; var hasPhysicalInput:Bool=false }
struct AudioApp: Identifiable, Equatable, Sendable {
    let id: String; var name: String; var url: URL?; var processes: [AudioObjectID]; var active: Bool; var sourceDevices: Set<AudioObjectID>
    var controllable: Bool { !id.contains(".unresolved.") }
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

// Read metadata only for the single package chosen by the user. No path crosses
// this boundary into the pin or into the routing preferences.
struct PinCandidate: Equatable {
    let bundleID: String
    let pin: PinnedApplication

    init?(selectedURL: URL?, excludedBundleID: String?) {
        guard let selectedURL, selectedURL.isFileURL else { return nil }
        let package = selectedURL.resolvingSymlinksInPath()
        guard package.pathExtension.lowercased() == "app",
              let values = try? package.resourceValues(forKeys: [.isDirectoryKey, .volumeIsLocalKey]),
              values.isDirectory == true, values.volumeIsLocal == true,
              let bundle = Bundle(url: package),
              bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL",
              let id = bundle.bundleIdentifier, Self.isStableIdentifier(id),
              id != excludedBundleID,
              let executable = bundle.executableURL?.resolvingSymlinksInPath(),
              executable.path.hasPrefix(package.path + "/"),
              (try? executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }

        let name = [bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
                    bundle.object(forInfoDictionaryKey: "CFBundleName") as? String,
                    package.deletingPathExtension().lastPathComponent]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? id
        bundleID = id
        pin = PinnedApplication(name: name)
    }

    private static func isStableIdentifier(_ id: String) -> Bool {
        guard !id.isEmpty, !id.contains(".unresolved.") else { return false }
        return id.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { segment in
            !segment.isEmpty && segment.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
            }
        }
    }

    @discardableResult
    func insert(into pins: inout [String: PinnedApplication]) -> Bool {
        guard pins[bundleID] == nil else { return false }
        pins[bundleID] = pin
        return true
    }
}

func visibleAudioApps(_ discovered: [AudioApp], preferences: [String: Preference],
                      pinned: [String: PinnedApplication]) -> [AudioApp] {
    var rows = discovered.filter { $0.active || preferences[$0.id]?.customized == true || pinned[$0.id] != nil }
    let visible = Set(rows.map(\.id))
    let missing = Set(pinned.keys).union(preferences.keys.filter { preferences[$0]?.customized == true }).subtracting(visible)
    let savedRows = missing.compactMap { id -> AudioApp? in
        guard let name = pinned[id]?.name ?? preferences[id]?.name else { return nil }
        let path = preferences[id]?.appPath
        return AudioApp(id: id, name: name, url: path.map { URL(fileURLWithPath: $0) },
                        processes: [], active: false, sourceDevices: [])
    }.sorted {
        let comparison = $0.name.localizedStandardCompare($1.name)
        return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
    }
    rows.append(contentsOf: savedRows)
    // The transition from an idle process to a saved placeholder must not reorder pins.
    let idlePins = rows.filter { !$0.active && pinned[$0.id] != nil }.sorted {
        let left = pinned[$0.id]?.name ?? $0.name
        let right = pinned[$1.id]?.name ?? $1.name
        let comparison = left.localizedStandardCompare(right)
        return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
    }
    return rows.filter { $0.active || pinned[$0.id] == nil } + idlePins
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

enum AppMixerConsent: String, Encodable { case notAsked, declined, enabled }

struct LocalDiagnostics: Encodable {
    let version: String
    let build: String
    let appMixerConsent: AppMixerConsent
    let processingEnabled: Bool
    let visibleOutputCount: Int
    let renderingRouteCount: Int
    let explicitRouteCount: Int
    let waitingExplicitRouteCount: Int
    let routeStateUncertain: Bool
    // No public nonprompting query for the process-tap TCC setting is used.
    let systemAudioPermission = "unknown"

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
        return devices.first(where: { $0.uid == uid && !$0.hasPhysicalInput }).map { .explicit($0.id) } ?? .wait
    }
    return devices.contains(where: { $0.id == defaultID && !$0.hasPhysicalInput }) ? .follow(defaultID) : .wait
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
    HALFailure(operation: L10n.text("Audio could not start. If you denied System Audio Recording, allow AppMixer in System Settings, then reopen it"), code: code,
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

struct PendingRouteWork {
    var scan = false
    var retry = false
    private(set) var pending = false

    mutating func enqueue(scan: Bool, retry: Bool) {
        self.scan = self.scan || scan
        self.retry = self.retry || retry
        pending = true
    }

    mutating func take() -> Self? {
        guard pending else { return nil }
        let result = self
        self = Self()
        return result
    }
}

func retainExplicitTap(enabled: Bool, preference: Preference?,
                       tracked: [AudioObjectID]? = nil, live: Set<AudioObjectID>? = nil) -> Bool {
    guard enabled, preference?.outputUID != nil else { return false }
    guard let tracked, let live else { return true }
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
    private var description: CATapDescription
    private(set) var outputID: AudioObjectID = 0
    private(set) var outputUID: String?
    private(set) var sourceMuteRequested = false
    private(set) var cleanupError: HALFailure?
    var callbacks: UInt64 { render.map { AMCallbacks($0) } ?? 0 }
    var renderedFrames: UInt64 { render.map { AMRenderedFrames($0) } ?? 0 }
    var nonzeroFrames: UInt64 { render.map { AMNonzeroFrames($0) } ?? 0 }
    init(processes: [AudioObjectID]) throws {
        self.processes=processes.sorted()
        description=CATapDescription(stereoMixdownOfProcesses:self.processes)
        description.name="AppMixer private process tap"; description.isPrivate=true
        description.muteBehavior = .mutedWhenTapped
        try checked(AudioHardwareCreateProcessTap(description,&tap),L10n.text("Create process tap"))
    }
    private func setDescription() throws {
        var a=HAL.address(kAudioTapPropertyDescription)
        var object=Unmanaged.passUnretained(description).toOpaque()
        try checked(AudioObjectSetPropertyData(tap,&a,0,nil,UInt32(MemoryLayout.size(ofValue:object)),&object),L10n.text("Update process tap"))
    }
    func updateProcesses(_ ids:[AudioObjectID]) throws {
        let next=ids.sorted(); guard next != processes else { return }
        description.processes=next
        try setDescription(); processes=next
    }
    func requestSourceMute() throws {
        description.muteBehavior = .muted
        try setDescription(); sourceMuteRequested=true
    }
    func start(output:OutputDevice) throws {
        guard stopOutput() else { throw cleanupError! }
        do {
            try validateOutput(output)
            let uid=try HAL.string(tap,kAudioTapPropertyUID)
            let dictionary:[String:Any]=[
                kAudioAggregateDeviceUIDKey:"local.appmixer.\(UUID().uuidString)",
                kAudioAggregateDeviceNameKey:"AppMixer · \(output.name)",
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
            // Never guess 'last input': an ambiguous stereo physical input is unsupported.
            guard inputs.count==1,candidates.count==1,let index=candidates.first,!outputs.isEmpty else {
                throw HALFailure(operation:L10n.text("Cannot uniquely identify the tap stream; this device is unsupported"),code:-1)
            }
            let tapFormat=formats[index]
            let start:UInt32=try HAL.value(inputs[index],kAudioStreamPropertyStartingChannel,UInt32(0))
            let offset=formats.prefix(index).reduce(UInt32(0)) { $0+$1.mChannelsPerFrame }
            let inputChannels=try HAL.configuredChannels(aggregate,scope:kAudioDevicePropertyScopeInput)
            guard start>0,start==offset+1,inputChannels==formats.reduce(0,{$0+$1.mChannelsPerFrame}),HAL.isFloat(tapFormat),tapFormat.mChannelsPerFrame==2 else {
                throw HALFailure(operation:L10n.text("Unsupported tap buffer layout"),code:-2)
            }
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
            render=state
            try checked(AMRegister(aggregate,state,&io),L10n.text("Register audio IO callback"))
            guard let io else { throw HALFailure(operation:L10n.text("Audio IO callback is unavailable"),code:-6) }
            try checked(AMEnableTapInputOnly(aggregate,io,UInt32(index)),L10n.text("Disable physical input streams"))
            try validateOutput(output)
            let activeDevices = try HAL.ids(aggregate, kAudioAggregateDevicePropertyActiveSubDeviceList)
            guard activeDevices == [output.id] else {
                throw HALFailure(operation:L10n.text("Aggregate output does not match the selected device"),code:-33)
            }
            startAttempted = true
            let startStatus = AudioDeviceStart(aggregate,io)
            guard startStatus == noErr else { throw audioStartFailure(startStatus) }
            try requestSourceMute()
            outputID=output.id
            outputUID=output.uid
        } catch {
            // The controller reads cleanupError separately to quarantine the session.
            // Keep the start error so its permission guidance still reaches the row.
            _ = stopOutput()
            throw error
        }
    }
    private func validateOutput(_ output: OutputDevice) throws {
        guard try HAL.string(output.id, kAudioDevicePropertyDeviceUID) == output.uid,
              try HAL.value(output.id, kAudioDevicePropertyDeviceIsAlive, UInt32(0)) == 1 else {
            throw HALFailure(operation:L10n.text("Output identity changed before audio start"),code:-32)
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
