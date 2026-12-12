import Foundation

/// Retry requests may coalesce while a previous route update is in flight.
enum RouteRetry: Equatable, Sendable {
    case none
    case apps(Set<String>)
    case all

    mutating func merge(_ incoming: Self) {
        switch (self, incoming) {
        case (.all, _), (_, .none): break
        case (.apps(let ids), .apps(let more)): self = .apps(ids.union(more))
        default: self = incoming
        }
    }
}

struct PendingRouteWork {
    var scan = false
    var retry = RouteRetry.none
    private(set) var pending = false

    mutating func enqueue(scan: Bool, retry: RouteRetry) {
        self.scan = self.scan || scan
        self.retry.merge(retry)
        pending = true
    }

    mutating func take() -> Self? {
        guard pending else { return nil }
        let result = self
        self = Self()
        return result
    }
}

/// Resetting the retry budget must never release quarantined resources.
struct RouteRecovery {
    private(set) var failed: Set<String> = []
    private var attempted: Set<String> = []

    mutating func reset(_ scope: RouteRetry) {
        switch scope {
        case .none: break
        case .all:
            failed.removeAll()
            attempted.removeAll()
        case .apps(let ids):
            failed.subtract(ids)
            attempted.subtract(ids)
        }
    }

    mutating func recordFailure(_ id: String) { failed.insert(id) }
    func hasAttempted(_ id: String) -> Bool { attempted.contains(id) }
    mutating func recordAttempt(_ id: String) { attempted.insert(id) }
}

/// Hardware listeners stay active. Even an offline saved route keeps the
/// fast fallback when enabled, so relaunch and reconnect latency is unchanged.
enum ScanCadence: TimeInterval {
    case responsive = 0.75
    case idle = 5

    static func select(visible: Bool, processing: Bool, hasCustomRoutes: Bool, softwareOutput: Bool,
                       settled: Bool) -> Self {
        visible || (processing && hasCustomRoutes) || softwareOutput || !settled ? .responsive : .idle
    }
}
