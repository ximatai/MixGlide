import CoreAudio

/// A process tap covers every stream in its process. Protect the whole app
/// when even one stream feeds a known microphone, including mixed paths.
struct AudioManagementPolicy: Equatable, Sendable {
    // Ignore both generations while upgrading or rolling back.
    private static let mixerID = "com.aruistar.mixglide"
    static let aggregatePrefix = mixerID + ".aggregate."

    static func isMixerApp(_ id: String) -> Bool {
        id == mixerID || id == "local.appmixer.prototype"
    }

    static func isMixerOutput(_ uid: String) -> Bool {
        uid.hasPrefix(aggregatePrefix) || uid.hasPrefix("local.appmixer.")
    }

    // Compatibility data only. SayAll reports USB and may start before its
    // device is visible. Neither transport nor duplex capability proves intent.
    private static let bridgeApps: Set<String> = ["com.hd838a.RemoteMic"]
    private static let bridgeOutputs: Set<String> = ["MiRemoteV2ch_UID"]

    static func isProtectedApp(_ id: String) -> Bool { bridgeApps.contains(id) }

    static func supportsVolumeControl(_ uid: String) -> Bool {
        !bridgeOutputs.contains(uid) && !isMixerOutput(uid)
    }

    var ignored: Set<String> = []
    private(set) var excludedProcesses: Set<AudioObjectID> = []
    private var protectedProcesses: [String: Set<AudioObjectID>] = [:]

    func excludes(_ id: String) -> Bool {
        Self.isProtectedApp(id) || ignored.contains(id) || protectedProcesses[id] != nil
    }

    // Missing device or owner observations do not prove a bridge stopped.
    // Keep evidence only for live processes, never across a confirmed exit.
    mutating func observe(_ apps: [AudioApp], devices: [OutputDevice], live: Set<AudioObjectID>) {
        let bridges = Set(devices.filter { !Self.supportsVolumeControl($0.uid) }.map(\.id))
        let knownOutputs = Set(devices.map(\.id))
        let unclassified = live.subtracting(apps.filter(\.hasResolvedOwner).flatMap(\.processes))
        var next: [String: Set<AudioObjectID>] = [:]
        for (id, processes) in protectedProcesses {
            let missing = processes.intersection(unclassified)
            if !missing.isEmpty { next[id] = missing }
        }
        for app in apps {
            let isBridge = !app.sourceDevices.isDisjoint(with: bridges)
            let incomplete = !app.sourceDevicesKnown || app.sourceDevices.isEmpty ||
                !app.sourceDevices.isSubset(of: knownOutputs)
            let wasProtected = protectedProcesses[app.id]?.isDisjoint(with: app.processes) == false
            if isBridge || (wasProtected && incomplete) {
                next[app.id, default: []].formUnion(app.processes)
            }
        }
        protectedProcesses = next

        // Keep the software master off excluded processes until we can
        // identify their owner again or confirm that the process exited.
        excludedProcesses.formIntersection(unclassified)
        for app in apps where excludes(app.id) {
            excludedProcesses.formUnion(app.processes)
        }
    }
}
