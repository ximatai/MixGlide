#if LOCAL_BETA
import Foundation

/// Only the local installer reads the old, non-sandboxed domain. It passes a
/// binary property list through stdin after AppMixer has flushed and exited.
/// Keep the store build independent of the old application's container.
enum BetaHandoff {
    enum Failure: Error { case invalidInput, persistence, wrongDomain }

    private static let dataKeys = [
        "Preferences.v1", "DeviceVolumes.v1", "PinnedApplications.v1",
        "SoftwareVolume.v1", "VolumeScenes.v1"
    ]

    static func translated(_ old: [String: Any]) throws -> [String: Any] {
        var values: [String: Any] = [:]
        func copy<T>(_ suffix: String, _: T.Type) throws {
            guard let value = old["AppMixer." + suffix] else { return }
            guard value is T else { throw Failure.invalidInput }
            values["MixGlide." + suffix] = value
        }
        for key in dataKeys { try copy(key, Data.self) }
        try copy("Appearance.v1", [String: Any].self)
        try copy("PinnedOrder.v1", [String].self)
        try copy("IgnoredApplications.v1", [String: String].self)
        try copy("PanelShortcutEnabled", Bool.self)
        // Never turn on a tap or infer macOS permission under a new ID.
        // Preserve an explicit pause. Otherwise show the introduction once.
        if let enabled = old["AppMixer.ProcessingEnabled"] as? Bool {
            if !enabled { values["MixGlide.ProcessingEnabled"] = false }
        } else {
            try copy("IntroductionDismissed.v1", Bool.self)
        }
        return values
    }

    static func apply(_ old: [String: Any], to defaults: UserDefaults, domain: String) throws -> Int {
        let current = defaults.persistentDomain(forName: domain) ?? [:]
        guard !current.keys.contains(where: { $0.hasPrefix("MixGlide.") }) else { return 0 }
        let values = try translated(old)
        guard !values.isEmpty else { return 0 }
        defaults.setPersistentDomain(current.merging(values) { original, _ in original }, forName: domain)
        guard defaults.synchronize() else { throw Failure.persistence }
        try verify(values, in: defaults, domain: domain)
        return values.count
    }

    private static func verify(_ values: [String: Any], in defaults: UserDefaults, domain: String) throws {
        let persisted = defaults.persistentDomain(forName: domain) ?? [:]
        guard NSDictionary(dictionary: persisted.filter { values[$0.key] != nil }).isEqual(to: values),
              !defaults.bool(forKey: "MixGlide.ProcessingEnabled") else { throw Failure.persistence }
    }

    static func run(verifyOnly: Bool) throws {
        guard let domain = Bundle.main.bundleIdentifier, domain == "com.aruistar.mixglide" else {
            throw Failure.wrongDomain
        }
        let input = FileHandle.standardInput.readDataToEndOfFile()
        guard let old = try PropertyListSerialization.propertyList(from: input, format: nil) as? [String: Any] else {
            throw Failure.invalidInput
        }
        let count: Int
        if verifyOnly {
            let values = try translated(old)
            try verify(values, in: .standard, domain: domain)
            count = values.count
        } else {
            count = try apply(old, to: .standard, domain: domain)
        }
        print(count)
    }

    // Transfer only this local review's screenshots. The caller doesn't need
    // permission to browse another application's container.
    static func collectReview(_ token: String) throws {
        guard let session = UUID(uuidString: token) else { throw Failure.invalidInput }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(session.uuidString)
        let marker = folder.appendingPathComponent("ready")
        for _ in 0..<100 {
            if fm.fileExists(atPath: marker.path) { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard fm.fileExists(atPath: marker.path) else { throw Failure.invalidInput }
        var images: [String: Data] = [:]
        for url in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) {
            guard url.lastPathComponent.wholeMatch(of: /(?:Panel|Settings|MenuMark|Microphone)-[A-F0-9-]{36}(?:\.view)?\.png/) != nil,
                  try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            images[url.lastPathComponent] = try Data(contentsOf: url)
        }
        let result = try PropertyListSerialization.data(fromPropertyList: images, format: .binary, options: 0)
        try FileHandle.standardOutput.write(contentsOf: result)
        for key in images.keys { try? fm.removeItem(at: folder.appendingPathComponent(key)) }
        try? fm.removeItem(at: marker)
        if (try? fm.contentsOfDirectory(atPath: folder.path).isEmpty) == true { try? fm.removeItem(at: folder) }
    }
}
#endif
