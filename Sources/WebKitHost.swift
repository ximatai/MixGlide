import AppKit
import Darwin

/// Only used for WebKit audio clients during discovery, never from an IOProc.
enum WebKitHost {
    // macOS has no documented contract for this symbol. A missing symbol or
    // failed lookup must leave the helper unassigned, not prevent app launch.
    private typealias Lookup = @convention(c) (pid_t) -> pid_t
    private static let lookup: Lookup? = {
        guard let handle = dlopen(nil, RTLD_LAZY) else { return nil }
        defer { dlclose(handle) }
        guard let pointer = dlsym(handle, "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(pointer, to: Lookup.self)
    }()

    struct Host {
        let id: String
        let name: String
        let url: URL

        init?(id: String?, name: String?, url: URL?) {
            guard let id, !id.isEmpty, !id.hasPrefix("com.apple.WebKit."),
                  !AudioManagementPolicy.isMixerApp(id),
                  let url, url.isFileURL, url.pathExtension == "app",
                  Bundle(url: url)?.bundleIdentifier == id else { return nil }
            self.id = id
            self.name = name ?? url.deletingPathExtension().lastPathComponent
            self.url = url
        }
    }

    static func resolve(_ pid: pid_t) -> Host? {
        guard let lookup else { return nil }
        return confirmed(pid, responsible: { lookup($0) }) { owner in
            guard let app = NSRunningApplication(processIdentifier: owner),
                  app.activationPolicy == .regular, app.processIdentifier == owner else { return nil }
            let host = Host(id: app.bundleIdentifier, name: app.localizedName, url: app.bundleURL)
            return app.isTerminated ? nil : host
        }
    }

    // The service can exit or change responsibility while AppKit is queried.
    static func confirmed(_ pid: pid_t, responsible: (pid_t) -> pid_t,
                          application: (pid_t) -> Host?) -> Host? {
        guard pid > 1, pid != getpid() else { return nil }
        let owner = responsible(pid)
        guard owner > 1, owner != pid, owner != getpid(),
              let host = application(owner), responsible(pid) == owner else { return nil }
        return host
    }
}
