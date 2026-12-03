import Foundation

enum MixerPanelSearch {
    static func matches(query: String, name: String, bundleID: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return true }
        return name.range(of: term, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                          locale: .current) != nil
            || bundleID.range(of: term, options: [.caseInsensitive, .widthInsensitive],
                              locale: Locale(identifier: "en_US_POSIX")) != nil
    }
}
