import Foundation

/// Display order for the pinned block. Pin membership and audio settings live separately.
struct PinnedOrder {
    private(set) var ids: [AudioApp.ID]

    init(saved: [AudioApp.ID] = [], pins: [AudioApp.ID: PinnedApplication] = [:]) {
        var seen: Set<AudioApp.ID> = []
        ids = saved.filter { pins[$0] != nil && seen.insert($0).inserted }

        let missing = pins.filter { !seen.contains($0.key) }.sorted {
            let comparison = $0.value.name.localizedStandardCompare($1.value.name)
            return comparison == .orderedSame ? $0.key < $1.key : comparison == .orderedAscending
        }
        ids.append(contentsOf: missing.map(\.key))
    }

    func canMove(_ id: AudioApp.ID, by offset: Int) -> Bool {
        moveIndices(id, by: offset) != nil
    }

    @discardableResult
    mutating func move(_ id: AudioApp.ID, by offset: Int) -> Bool {
        guard let (source, target) = moveIndices(id, by: offset) else { return false }
        ids.swapAt(source, target)
        return true
    }

    private func moveIndices(_ id: AudioApp.ID, by offset: Int) -> (Int, Int)? {
        guard offset == -1 || offset == 1, let source = ids.firstIndex(of: id) else { return nil }
        let target = source + offset
        return ids.indices.contains(target) ? (source, target) : nil
    }

    func arrange(_ rows: [AudioApp]) -> [AudioApp] {
        guard !ids.isEmpty else { return rows }
        let pinnedIDs = Set(ids)
        var pinnedRows: [AudioApp.ID: AudioApp] = [:]
        let ordinary = rows.filter { row in
            guard pinnedIDs.contains(row.id) else { return true }
            pinnedRows[row.id] = row
            return false
        }
        return ordinary + ids.compactMap { pinnedRows[$0] }
    }
}
