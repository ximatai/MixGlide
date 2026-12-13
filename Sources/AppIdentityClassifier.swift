import AppKit

/// Presentation metadata only. Never use this classification to decide which audio to process.
enum AppIdentityClassifier {
    static func isSystemComponent(_ app: AudioApp) -> Bool {
        if let url = app.url {
            guard url.isFileURL, url.path.hasPrefix("/System/Library/CoreServices/") else { return false }
            let hosts = NSRunningApplication.runningApplications(withBundleIdentifier: app.id)
                .filter { !$0.isTerminated && $0.bundleURL == url }
            return !hosts.isEmpty && hosts.allSatisfy { isSystemHelper(url, policy: $0.activationPolicy) }
        }
        guard app.hasResolvedOwner, let name = app.id.split(separator: ".").last else { return false }
        return serviceRecords[app.id, default: []].contains { record in
            guard let data = try? Data(contentsOf: record),
                  let job = try? PropertyListDecoder().decode(Service.self, from: data),
                  let program = job.program ?? job.arguments?.first else { return false }
            let executable = URL(fileURLWithPath: program)
            return isSystemService(executable) && executable.lastPathComponent == name
        }
    }

    private struct Service: Decodable {
        let program: String?
        let arguments: [String]?
        enum CodingKeys: String, CodingKey {
            case program = "Program"
            case arguments = "ProgramArguments"
        }
    }

    // HAL may report a service identifier or just its executable name. Match
    // both against OS registrations, never against user or third-party jobs.
    private static let serviceRecords: [String: [URL]] = {
        var records: [String: [URL]] = [:]
        for folder in ["/System/Library/LaunchAgents", "/System/Library/LaunchDaemons"] {
            let directory = URL(fileURLWithPath: folder, isDirectory: true)
            let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            for file in files ?? [] where file.pathExtension == "plist" {
                let id = file.deletingPathExtension().lastPathComponent
                guard id.hasPrefix("com.apple."), let name = id.split(separator: ".").last else { continue }
                records[id, default: []].append(file)
                records[String(name), default: []].append(file)
            }
        }
        return records
    }()

    static func isSystemHelper(_ url: URL, policy: NSApplication.ActivationPolicy) -> Bool {
        url.isFileURL && url.standardizedFileURL.path.hasPrefix("/System/Library/CoreServices/")
            && (policy == .accessory || policy == .prohibited)
    }

    static func isSystemService(_ executable: URL) -> Bool {
        guard executable.isFileURL else { return false }
        let directory = executable.standardizedFileURL.deletingLastPathComponent().path
        return directory == "/usr/libexec" || directory == "/usr/sbin"
    }
}
