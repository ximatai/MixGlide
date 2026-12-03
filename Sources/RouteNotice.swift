// Presentation metadata carried with the existing controller status.
struct RouteNotice: Equatable, Sendable {
    enum Display: Equatable, Sendable {
        case detail, waitingForApp, missingOutputHeld
    }

    let message: String
    let display: Display

    init(_ message: String, display: Display = .detail) {
        self.message = message
        self.display = display
    }
}
