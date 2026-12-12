import Foundation

/// A settings row is a projection of stored choices, never a playback source.
struct ManagedApp: Identifiable, Equatable {
    let id: String
    let name: String
    let ignored: Bool
    let pinned: Bool
    let remembersVolume: Bool
    let outputUID: String?
    let outputName: String?

    static func sorted(_ rows: [Self]) -> [Self] {
        rows.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
}
