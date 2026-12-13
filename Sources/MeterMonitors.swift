import CoreAudio

struct MeterReadout: Sendable {
    var peaks: [String: Float] = [:]
    var windows: [String: SpectrumWindow] = [:]
    var showPermissionGuidance = false

    mutating func collect(_ source: any MeterSource, id: String, spectrum: Bool) {
        peaks[id] = source.takeInputPeak()
        windows[id] = source.takeSpectrum(enabled: spectrum)
    }
}

/// Owned synchronously by AudioController. These taps only observe applications
/// whose processes are not already covered by a route or reserved for one.
final class MeterMonitors {
    private struct Failure {
        let processes: [AudioObjectID]
        let audioStartFailed: Bool
    }

    private let makeMonitor: @Sendable ([AudioObjectID]) throws -> any MeterSession
    private var sessions: [String: any MeterSession] = [:]
    private var failures: [String: Failure] = [:]
    // Block new monitors after the first unconfirmed close, bounding this list
    // to the sessions already allocated at that point.
    private var pendingCleanup: [any MeterSession] = []

    init(makeMonitor: @escaping @Sendable ([AudioObjectID]) throws -> any MeterSession) {
        self.makeMonitor = makeMonitor
    }

    var hasStream: Bool { !sessions.isEmpty }
    var holdsAudioResources: Bool { hasStream || !pendingCleanup.isEmpty }
    var startFailed: Bool { failures.values.contains(where: \.audioStartFailed) }

    func readout(spectrumIDs: Set<String>) -> MeterReadout {
        var result = MeterReadout()
        for (id, session) in sessions { result.collect(session, id: id, spectrum: spectrumIDs.contains(id)) }
        return result
    }

    func reconcile(_ apps: [AudioApp], excluding excluded: Set<AudioObjectID>) {
        let candidates = Dictionary(uniqueKeysWithValues: apps.compactMap { app -> (String, [AudioObjectID])? in
            guard app.active, app.controllable, !app.processes.isEmpty,
                  excluded.isDisjoint(with: app.processes) else { return nil }
            return (app.id, app.processes.sorted())
        })
        for (id, session) in sessions where candidates[id] != session.processes {
            sessions.removeValue(forKey: id)
            closeMeter(session)
        }
        failures = failures.filter { candidates[$0.key] == $0.value.processes }
        for (id, processes) in candidates where sessions[id] == nil && failures[id] == nil {
            guard pendingCleanup.isEmpty else { break }
            do {
                let session = try makeMonitor(processes)
                do {
                    try session.startMonitoring()
                    sessions[id] = session
                } catch {
                    closeMeter(session)
                    throw error
                }
            } catch {
                // A failed monitor falls back to activity status. Retry on a new panel session or process list.
                let startFailed = (error as? HALFailure)?.presentationOperation != nil
                failures[id] = Failure(processes: processes, audioStartFailed: startFailed)
            }
        }
    }

    private func closeMeter(_ session: any MeterSession) {
        if !session.close() { pendingCleanup.append(session) }
    }

    func stop() {
        for session in sessions.values {
            closeMeter(session)
        }
        sessions.removeAll()
        failures.removeAll()
    }

    func shutdown() {
        stop()
        // TapSession refuses unsafe teardown when callback stop is uncertain.
        pendingCleanup.removeAll { $0.close() }
    }
}

/// Only changes in effective demand cross from the panel to the audio actor.
struct MeterSubscription {
    private(set) var requested = false
    private(set) var generation: UInt64 = 0

    mutating func update(enabled: Bool, visible: Bool) -> Bool {
        let next = enabled && visible
        guard requested != next else { return false }
        requested = next
        generation &+= 1
        return true
    }
}
