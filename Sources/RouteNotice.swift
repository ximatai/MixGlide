struct RouteFailureInfo: Equatable, Encodable, Sendable {
    static let isolationCode: Int32 = -35
    enum Stage: String, Encodable, Sendable { case capture, layout, outputStart, rendering, hold }
    let stage: Stage
    let code: Int32?
    let retryPending: Bool
}

// Presentation metadata carried with the existing controller status.
struct RouteNotice: Equatable, Sendable {
    enum Display: Equatable, Sendable {
        case detail, safetyDetail, waitingForApp, missingOutputHeld
        case transition, inventoryUnknown, processingOff
        case failure(revision: UInt64, selectedOutputUID: String?, evidence: FailureEvidence)
    }

    enum FailureEvidence: Equatable, Sendable {
        case confirmedRoute, authorizationUnverified, unspecified
    }

    enum SafetyEvidence: Equatable, Sendable {
        case sourceMuteRequested, originalPlaybackMayContinue
    }

    let message: String
    let display: Display
    let safetyEvidence: SafetyEvidence?
    let failure: RouteFailureInfo?

    init(_ message: String, display: Display = .detail, safetyEvidence: SafetyEvidence? = nil,
         failure: RouteFailureInfo? = nil) {
        self.message = message
        self.display = display
        self.safetyEvidence = safetyEvidence
        self.failure = failure
    }
}

enum MixerRowIssue: Equatable, Sendable {
    case outputUnavailable
    case routingFailed(detail: String)
    case safetyWarning(detail: String)
    case status(detail: String)
}

enum MixerPermissionNotice: Equatable, Sendable {
    case appDeclined, systemUnverified
}

func currentRouteNotice(
    _ notice: RouteNotice?, revision: UInt64, appliedRevision: UInt64?
) -> RouteNotice? {
    guard let notice else { return nil }
    if notice.display == .transition || notice.display == .safetyDetail { return notice }
    // Keep the last observed safety warning until a newer controller snapshot
    // arrives. Ordinary stale failures must not look like current route results.
    if appliedRevision != revision, notice.safetyEvidence != nil,
       case let .failure(failureRevision, _, _) = notice.display,
       failureRevision == appliedRevision { return notice }
    guard appliedRevision == revision else { return nil }
    if case let .failure(failureRevision, _, _) = notice.display, failureRevision != revision {
        return nil
    }
    return notice
}

func retainedFailure(
    _ notice: RouteNotice, sameAttempt: Bool, remainsFailed: Bool,
    revision: UInt64, selectedOutputUID: String?
) -> RouteNotice? {
    guard case let .failure(_, previousUID, evidence) = notice.display else { return notice }
    // Distinct unavailable selections can both resolve to the same low-level wait attempt.
    guard sameAttempt, remainsFailed, previousUID == selectedOutputUID else { return nil }
    return RouteNotice(notice.message, display: .failure(revision: revision,
                                                        selectedOutputUID: selectedOutputUID, evidence: evidence),
                       safetyEvidence: notice.safetyEvidence, failure: notice.failure)
}

func confirmedOutputUnavailable(uid: String?, inventoryKnown: Bool, containsUID: Bool) -> Bool {
    uid != nil && inventoryKnown && !containsUID
}

func classifyMixerRowIssue(
    outputUnavailable: Bool,
    currentNotice: RouteNotice?,
    rendering: Bool,
    globallyBlocked: Bool,
    showUnrenderedDetail: Bool = false
) -> MixerRowIssue? {
    if let notice = currentNotice, notice.display == .safetyDetail || notice.safetyEvidence != nil {
        return .safetyWarning(detail: notice.message)
    }
    guard !globallyBlocked, !rendering, currentNotice?.display != .transition else { return nil }
    if let currentNotice, case let .failure(_, _, evidence) = currentNotice.display,
       evidence != .authorizationUnverified {
        return .routingFailed(detail: currentNotice.message)
    }
    if outputUnavailable { return .outputUnavailable }
    if let currentNotice, showUnrenderedDetail, currentNotice.display == .detail {
        return .status(detail: currentNotice.message)
    }
    return nil
}

func classifyMixerPermissionNotice(
    appDeclined: Bool, systemUnverified: Bool, globalError: Bool, presentingConsent: Bool
) -> MixerPermissionNotice? {
    guard !globalError, !presentingConsent else { return nil }
    if appDeclined { return .appDeclined }
    return systemUnverified ? .systemUnverified : nil
}

/// One publication boundary for the notice and render evidence of every app.
/// A saved preference or an old rendered frame cannot establish current playback.
struct RouteObservations: Equatable, Sendable {
    var notices: [String: RouteNotice] = [:]
    var rendering: Set<String> = []

    mutating func inventoryUnavailable(for ids: some Sequence<String>) {
        rendering.removeAll()
        for id in ids {
            // Discovery failure is not evidence that a previous mute or cleanup failure cleared.
            if let previous = notices[id],
               previous.display == .safetyDetail || previous.safetyEvidence != nil {
                notices[id] = RouteNotice(previous.message, display: .safetyDetail,
                                          safetyEvidence: previous.safetyEvidence, failure: previous.failure)
            } else {
                notices[id] = RouteNotice(L10n.text("Device state unknown · playback not verified"),
                                          display: .inventoryUnknown)
            }
        }
    }

    mutating func switchingOutput(for id: String) {
        rendering.remove(id)
        guard notices[id]?.display != .safetyDetail, notices[id]?.safetyEvidence == nil else { return }
        notices[id] = RouteNotice(L10n.text("Switching output · playback is not verified"), display: .transition)
    }

    func issue(for id: String, revision: UInt64, appliedRevision: UInt64?, enabled: Bool,
               controllable: Bool, customized: Bool, unavailable: Bool, blocked: Bool) -> MixerRowIssue? {
        let notice = currentRouteNotice(notices[id], revision: revision, appliedRevision: appliedRevision)
        let safety = notice?.display == .safetyDetail || notice?.safetyEvidence != nil
        guard appliedRevision == revision || safety else { return nil }
        return classifyMixerRowIssue(outputUnavailable: unavailable,
                                     currentNotice: enabled || !controllable || safety ? notice : nil,
                                     rendering: rendering.contains(id), globallyBlocked: blocked,
                                     showUnrenderedDetail: !controllable || customized)
    }
}

enum MixerRowState: Equatable {
    case original, saved, waiting, updating, processing, muted, zeroVolume, paused, attention, unavailable

    static func resolve(issue: MixerRowIssue?, customized: Bool, enabled: Bool, current: Bool,
                        blocked: Bool, rendering: Bool, muted: Bool, online: Bool, zeroVolume: Bool = false,
                        safetyEvidence: RouteNotice.SafetyEvidence? = nil) -> Self {
        if case .outputUnavailable = issue { return .unavailable }
        if case .safetyWarning = issue { return safetyEvidence == .sourceMuteRequested ? .paused : .attention }
        if case .routingFailed = issue { return .attention }
        guard customized else { return .original }
        guard enabled else { return .saved }
        guard online else { return .waiting }
        if blocked { return .attention }
        guard current else { return .updating }
        if rendering {
            if muted { return .muted }
            return zeroVolume ? .zeroVolume : .processing
        }
        return issue == nil ? .updating : .waiting
    }

    var title: String {
        switch self {
        case .original: L10n.text("Original")
        case .saved: L10n.text("Saved")
        case .waiting: L10n.text("Waiting")
        case .updating: L10n.text("Updating")
        case .processing: L10n.text("Processing")
        case .zeroVolume: L10n.text("Zero volume")
        case .paused: L10n.text("Processing paused")
        case .muted: L10n.text("Muted")
        case .attention: L10n.text("Check audio")
        case .unavailable: L10n.text("Output unavailable")
        }
    }
}
