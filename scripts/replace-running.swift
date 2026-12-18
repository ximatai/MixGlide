// Run from the project root with the verified local beta directory.
import AppKit
import Darwin

let fm = FileManager.default
let root = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("build").resolvingSymlinksInPath()
let identifier = "com.aruistar.mixglide"
let predecessor = "local.appmixer.prototype"
let reviewPage = ProcessInfo.processInfo.environment["MIXGLIDE_REVIEW_SETTINGS"]
let reviewMicrophone = ProcessInfo.processInfo.environment["MIXGLIDE_REVIEW_MICROPHONE"] == "1"
let reviewSettings = reviewPage == "1" || reviewPage == "general"
let session = UUID().uuidString

func instances() -> [NSRunningApplication] {
    [identifier, predecessor].flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
}
func stop(_ reason: String) -> Never {
    print(reason)
    exit(1)
}
func verify(_ app: URL, id: String) throws {
    let check = Process()
    check.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    check.arguments = ["--verify", "--strict", "--deep", "-R", "=identifier \"\(id)\"", app.path]
    try check.run()
    check.waitUntilExit()
    guard check.terminationStatus == 0 else { throw CocoaError(.executableNotLoadable) }
}
func swap(_ a: URL, _ b: URL) throws {
    guard renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
}
func launch(_ app: URL, review: Bool) async throws -> NSRunningApplication {
    let config = NSWorkspace.OpenConfiguration()
    if review {
        // Exercise the first menu from a background launch, as at login.
        config.activates = false
        config.arguments = ["--review-panel", session]
        if reviewMicrophone { config.arguments.append("--review-microphone") }
        if reviewSettings { config.arguments.append("--review-settings") }
        if reviewPage == "general" { config.arguments.append("--review-general") }
    }
    return try await NSWorkspace.shared.openApplication(at: app, configuration: config)
}

// These beta-only commands exit before initializing the mixer or any tap.
// No preference file is written into the project or the app package.
func runBeta(_ app: URL, _ arguments: [String], input: Data = Data()) throws -> Data {
    let process = Process()
    let request = Pipe(), response = Pipe()
    process.executableURL = app.appendingPathComponent("Contents/MacOS/MixGlide")
    process.arguments = arguments
    process.standardInput = request
    process.standardOutput = response
    try process.run()
    try request.fileHandleForWriting.write(contentsOf: input)
    try request.fileHandleForWriting.close()
    let result = response.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
    return result
}

func migrate(_ app: URL) throws {
    guard let old = UserDefaults.standard.persistentDomain(forName: predecessor) else {
        throw CocoaError(.fileReadUnknown)
    }
    let preferences = old.filter { $0.key.hasPrefix("AppMixer.") }
    let input = try PropertyListSerialization.data(fromPropertyList: preferences, format: .binary, options: 0)
    let result = try runBeta(app, ["--beta-import-preferences"], input: input)
    guard let count = Int(String(decoding: result, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) else {
        throw CocoaError(.propertyListReadCorrupt)
    }
    if count > 0 {
        guard try runBeta(app, ["--beta-verify-preferences"], input: input) == result else { throw CocoaError(.fileReadCorruptFile) }
        print("Verified \(count) preference keys in the sandbox. Processing requires new consent.")
    } else {
        print("No settings transferred. Existing MixGlide settings were left untouched.")
    }
}

func collectReview(_ app: URL) throws {
    let data = try runBeta(app, ["--beta-collect-review", session])
    guard let images = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Data] else {
        throw CocoaError(.propertyListReadCorrupt)
    }
    for (name, image) in images {
        guard name == (name as NSString).lastPathComponent, name.hasSuffix(".png"),
              image.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { throw CocoaError(.fileReadCorruptFile) }
        let url = app.deletingLastPathComponent().appendingPathComponent(name)
        try image.write(to: url, options: .withoutOverwriting)
        print("Review: \(url.path)")
    }
    guard images.keys.contains(where: { $0.hasPrefix("Panel-") }),
          !reviewMicrophone || images.keys.contains(where: { $0.hasPrefix("Microphone-") }),
          !reviewSettings || images.keys.contains(where: { $0.hasPrefix("Settings-") }) else {
        throw CocoaError(.fileNoSuchFile)
    }
}

guard CommandLine.arguments.count == 2 else { stop("Supply one verified beta directory") }
let source = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("MixGlide.app").resolvingSymlinksInPath()
let active = instances()
guard active.count == 1, let old = active.first, let oldID = old.bundleIdentifier,
      let previous = old.bundleURL?.resolvingSymlinksInPath(),
      previous.lastPathComponent == (oldID == predecessor ? "AppMixer.app" : "MixGlide.app"),
      [previous, source].allSatisfy({ $0.deletingLastPathComponent().deletingLastPathComponent().path == root.path }) else {
    stop("Expected exactly one running project beta under build/")
}
let dir = previous.deletingLastPathComponent()
let target = dir.appendingPathComponent("MixGlide.app")
guard target.path != source.path, oldID == identifier || !fm.fileExists(atPath: target.path) else {
    stop("Use a separate candidate and a free destination for the first upgrade")
}
try verify(source, id: identifier)
try verify(previous, id: oldID)
let binary = try Data(contentsOf: source.appendingPathComponent("Contents/MacOS/MixGlide"), options: .mappedIfSafe)
guard ["--beta-import-preferences", "--beta-verify-preferences", "--beta-collect-review", "--review-settings"].allSatisfy({
    binary.range(of: Data($0.utf8)) != nil
}) else { stop("The candidate is not a local review build") }
let backup = dir.appendingPathComponent("Rollback-\(UUID().uuidString)").appendingPathComponent(previous.lastPathComponent)
try fm.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: false)
try fm.copyItem(at: source, to: backup)
try verify(backup, id: identifier)
guard instances().count == 1, !old.isTerminated, old.terminate() else { stop("Could not request orderly shutdown") }
for _ in 0..<150 {
    if old.isTerminated && instances().isEmpty { break }
    try await Task.sleep(for: .milliseconds(100))
}
guard old.isTerminated && instances().isEmpty else { stop("Previous instance still present. No replacement performed.") }
var swapped = false
var renamed = false
do {
    if oldID == predecessor {
        try migrate(source)
        // A just-exited command-line helper can still be listed by Launch Services.
        for _ in 0..<20 {
            if instances().isEmpty { break }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
    guard instances().isEmpty else { throw CocoaError(.executableLoad) }
    try swap(previous, backup)
    swapped = true
    if oldID == predecessor {
        try fm.moveItem(at: previous, to: target)
        renamed = true
    }
    let app = try await launch(target, review: true)
    try await Task.sleep(for: .seconds(3))
    guard !app.isTerminated, instances().count == 1, app.bundleIdentifier == identifier,
          app.bundleURL?.resolvingSymlinksInPath().path == target.path else {
        throw CocoaError(.executableLoad)
    }
    print("Running PID \(app.processIdentifier) at \(target.path)\nRollback: \(backup.path)")
} catch {
    if instances().isEmpty {
        if renamed { try fm.moveItem(at: target, to: previous) }
        if swapped { try swap(previous, backup) }
        _ = try await launch(previous, review: false)
    }
    stop("Update failed: \(error). Check \(previous.path) and \(backup.path)")
}
do { try collectReview(target) }
catch { stop("Replacement completed but review capture is incomplete: \(error)") }
