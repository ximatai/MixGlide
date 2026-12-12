// Run from the project root with the verified beta directory as the sole argument.
import AppKit
import Darwin

let fm = FileManager.default
let root = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("build").resolvingSymlinksInPath()
let identifier = "local.appmixer.prototype"
func instances() -> [NSRunningApplication] {
    NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
}
func stop(_ reason: String) -> Never {
    print(reason)
    exit(1)
}
func verify(_ app: URL) throws {
    let check = Process()
    check.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    check.arguments = ["--verify", "--strict", "--deep", "-R", "=identifier \"\(identifier)\"", app.path]
    try check.run()
    check.waitUntilExit()
    guard check.terminationStatus == 0 else { stop("Invalid AppMixer signature") }
}
func swap(_ a: URL, _ b: URL) throws {
    guard renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
}
func launch(_ app: URL, review: Bool) async throws -> NSRunningApplication {
    let config = NSWorkspace.OpenConfiguration()
    if review {
        config.arguments = ["--review-panel"]
        if ProcessInfo.processInfo.environment["APPMIXER_REVIEW_SETTINGS"] == "1" {
            config.arguments.append("--review-settings")
        }
    }
    return try await NSWorkspace.shared.openApplication(at: app, configuration: config)
}

guard CommandLine.arguments.count == 2 else { stop("Supply one verified beta directory") }
let source = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("AppMixer.app").resolvingSymlinksInPath()
let active = instances()
guard active.count == 1, let old = active.first, let target = old.bundleURL?.resolvingSymlinksInPath(),
      target.lastPathComponent == "AppMixer.app", source.path != target.path,
      [target, source].allSatisfy({ $0.deletingLastPathComponent().deletingLastPathComponent().path == root.path }) else {
    stop("Expected one running project beta and a separate candidate under build/")
}
try verify(source)
try verify(target)
let dir = target.deletingLastPathComponent()
let backup = dir.appendingPathComponent("Rollback-\(UUID().uuidString)").appendingPathComponent("AppMixer.app")
try fm.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: false)
try fm.copyItem(at: source, to: backup)
try verify(backup)
guard instances().count == 1, !old.isTerminated, old.terminate() else { stop("Could not request orderly shutdown") }
for _ in 0..<150 {
    if old.isTerminated && instances().isEmpty { break }
    try await Task.sleep(for: .milliseconds(100))
}
guard old.isTerminated && instances().isEmpty else { stop("Previous instance still present. No replacement performed.") }
var swapped = false
do {
    try swap(target, backup)
    swapped = true
    let app = try await launch(target, review: true)
    try await Task.sleep(for: .seconds(3))
    guard !app.isTerminated, instances().count == 1, app.bundleURL?.resolvingSymlinksInPath().path == target.path else {
        throw CocoaError(.executableLoad)
    }
    print("Running PID \(app.processIdentifier) at \(target.path)\nRollback: \(backup.path)")
} catch {
    if instances().isEmpty {
        if swapped { try swap(target, backup) }
        _ = try await launch(target, review: false)
    }
    stop("Update failed: \(error). Check \(target.path) and \(backup.path)")
}
