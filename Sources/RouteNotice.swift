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

    init(_ message: String, display: Display = .detail, safetyEvidence: SafetyEvidence? = nil) {
        self.message = message
        self.display = display
        self.safetyEvidence = safetyEvidence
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
                       safetyEvidence: notice.safetyEvidence)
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
