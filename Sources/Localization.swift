import Foundation

nonisolated enum L10n {
    static func text(_ key: String, _ arguments: CVarArg...) -> String {
        let format = NSLocalizedString(key, value: key, comment: "")
        guard !arguments.isEmpty else { return format }
        return String(format: format, locale: Locale.current, arguments: arguments)
    }

    static func percent(_ volume: Double) -> String {
        (volume / 100).formatted(.percent.precision(.fractionLength(0)))
    }
}
