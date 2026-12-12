import Foundation

// A tap can start without delivering audio after access is declined. A quiet
// stream alone cannot establish why, so the UI offers guidance, not a denial diagnosis.
struct MeterPermissionFeedback {
    private var observedSignal = false
    private var waitingSince: ContinuousClock.Instant?

    mutating func needsGuidance(hasMonitoringStream: Bool, startFailed: Bool,
                                hasSignal: Bool, at now: ContinuousClock.Instant) -> Bool {
        observedSignal = observedSignal || hasSignal
        guard !observedSignal else { return false }
        if startFailed { return true }
        guard hasMonitoringStream else {
            waitingSince = nil
            return false
        }
        if let waitingSince { return waitingSince.duration(to: now) >= .seconds(2) }
        waitingSince = now
        return false
    }
}

// Positive process-output metadata only. It says nothing about samples or destination.
struct ProcessOutputActivity: Equatable, Sendable {
    let appIDs: Set<String>
    let observedAt: ContinuousClock.Instant

    var expiresAt: ContinuousClock.Instant { observedAt.advanced(by: .seconds(3)) }

    init?(apps: [AudioApp], observedAt: ContinuousClock.Instant) {
        let ids = Set(apps.lazy.filter { $0.controllable && $0.active && !$0.processes.isEmpty }.map(\.id))
        guard !ids.isEmpty else { return nil }
        appIDs = ids
        self.observedAt = observedAt
    }

    // A fresh sample for the same active apps only extends the expiry.
    // After a gap the same IDs must be allowed to light up again.
    func refreshesBadges(after previous: Self?, at now: ContinuousClock.Instant) -> Bool {
        guard let previous, previous.appIDs == appIDs else { return true }
        return previous.expiresAt <= now && expiresAt > now
    }

    func currentAppIDs(at now: ContinuousClock.Instant) -> Set<String> {
        now < expiresAt ? appIDs : []
    }
}

// Handles delivery order independently of routing preferences.
struct ProcessOutputActivityFeed {
    private var sequence: UInt64 = 0
    private(set) var sleeping = false
    private var notBefore: ContinuousClock.Instant
    private(set) var latest: ProcessOutputActivity?

    init(startedAt: ContinuousClock.Instant) {
        notBefore = startedAt
    }

    mutating func setSleeping(_ sleeping: Bool, at now: ContinuousClock.Instant) {
        self.sleeping = sleeping
        notBefore = now
        latest = nil
    }

    mutating func accept(_ observation: ProcessOutputActivity?, sequence: UInt64) {
        guard sequence > self.sequence else { return }
        self.sequence = sequence
        latest = observation.flatMap { !sleeping && $0.observedAt >= notBefore ? $0 : nil }
    }
}
