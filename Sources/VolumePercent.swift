import Foundation

func parseVolumePercent(_ text: String, locale: Locale) -> Int? {
    let formatter = NumberFormatter()
    formatter.locale = locale
    formatter.numberStyle = .percent
    let signs = Set(["%", "％", "٪", formatter.percentSymbol ?? "%"])
    var digits = text.trimmingCharacters(in: .whitespaces)
    // Consume at most one sign. Spaces next to it are common in localized input.
    for sign in signs.sorted(by: { $0.count > $1.count }) where !sign.isEmpty {
        if digits.hasPrefix(sign) {
            digits = String(digits.dropFirst(sign.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        if digits.hasSuffix(sign) {
            digits = String(digits.dropLast(sign.count)).trimmingCharacters(in: .whitespaces)
            break
        }
    }

    guard !digits.isEmpty else { return nil }
    var value = 0
    for scalar in digits.unicodeScalars {
        guard scalar.properties.generalCategory == .decimalNumber,
              let digit = scalar.properties.numericValue else { return nil }
        value = value * 10 + Int(digit)
        guard value <= 100 else { return nil }
    }
    return value
}
