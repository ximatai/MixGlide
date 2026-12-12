import CoreAudio

/// A process tap covers every stream in its process. Protect the whole app
/// when even one stream feeds a known microphone, including mixed paths.
struct AudioManagementPolicy: Sendable {
    // Compatibility data only. SayAll reports USB and may start before its
    // device is visible. Neither transport nor duplex capability proves intent.
    private static let bridgeApps: Set<String> = ["com.hd838a.RemoteMic"]
    private static let bridgeOutputs: Set<String> = ["MiRemoteV2ch_UID"]

    static func isProtectedApp(_ id: String) -> Bool { bridgeApps.contains(id) }

    static func supportsVolumeControl(_ uid: String) -> Bool {
        !bridgeOutputs.contains(uid)
    }

    var ignored: Set<String> = []
    private(set) var protectedSources: Set<String> = []

    func excludes(_ id: String) -> Bool {
        Self.isProtectedApp(id) || ignored.contains(id) || protectedSources.contains(id)
    }

    mutating func observe(_ apps: [AudioApp], devices: [OutputDevice]) {
        let bridges = Set(devices.filter { !Self.supportsVolumeControl($0.uid) }.map(\.id))
        protectedSources = Set(apps.filter { !$0.sourceDevices.isDisjoint(with: bridges) }.map(\.id))
    }
}
