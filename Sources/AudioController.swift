import Foundation
import CoreAudio
import Synchronization

struct AudioSnapshot: Sendable {
    var revision: UInt64
    var sequence: UInt64
    var policy: AudioManagementPolicy
    var discoveryKnown: Bool
    var apps: [AudioApp]
    var devices: [OutputDevice]
    var outputInventoryKnown: Bool
    var sleeping: Bool
    var processOutputActivity: ProcessOutputActivity?
    var hasUnverifiedAudioStart: Bool
    var holdsAudioResources: Bool
    var defaultID: AudioObjectID
    var routes: RouteObservations
    var softwareOutput: SoftwareOutputState?
    var error: String?
    var routeStateUncertain: Bool
}
private struct AttemptKey: Equatable {
    var processes:[AudioObjectID]
    var route:RouteDecision
    var selectedUID: String?
    var uid:String?
    var deviceID: AudioObjectID?
    var layout:[UInt64]
    var active:Bool
}
// The only owner of listeners, device discovery, routing state and all tap/aggregate handles.
// Resource transitions contain no await; a transition cannot interleave with another transition.
actor AudioController {
    private let intent: RouteRevision

    private let backend: any AudioRouteBackend

    private let monitors: MeterMonitors
    private let now: @Sendable () -> ContinuousClock.Instant

    init(intent: RouteRevision, backend: any AudioRouteBackend = CoreAudioRouteBackend(),
         makeMonitor: @escaping @Sendable ([AudioObjectID]) throws -> any MeterSession = {
             try TapSession(processes: $0, monitoringOnly: true)
         },
         now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.monitors = MeterMonitors(makeMonitor: makeMonitor)
        self.now = now
        self.intent = intent
        self.backend = backend
    }

    private var apps:[AudioApp]=[]
    private var policy = AudioManagementPolicy()
    private var discoveredApps:[AudioApp]=[]
    private var processOutputActivity: ProcessOutputActivity?
    private var ownerCache:[AudioObjectID:CachedProcessOwner]=[:]
    private var devices:[OutputDevice]=[]
    private var preferences:[String:Preference]=[:]
    private var outputInventoryKnown = false
    private var observations = RouteObservations()
    private var enabled=false
    private var defaultID:AudioObjectID=0
    private var awaitingDefaultScan = false
    private var bluetoothReadyAfter: [String: ContinuousClock.Instant] = [:]
    private var liveObjects: Set<AudioObjectID>?
    private var topologyKnown = false
    private var sourceMembershipUnknown = false
    private var globalError:String?
    private var fatalError:String?
    private var sessions:[String: any ApplicationAudioSession]=[:]
    private var softwareOutput: SoftwareOutputState?
    private var softwareSession: (any SoftwareAudioSession)?
    private var softwareCleanupFailure: (session: any SoftwareAudioSession, uid: String, gain: Float)?
    private var verificationTask: Task<Void, Never>?
    private static let firstSignalCheck: Duration = .milliseconds(450)
    private static let verificationTimeout: Duration = .seconds(3)
    private var softwareLayout: [UInt64]?
    private var softwareSelfProcess: AudioObjectID?
    private var softwareFrames: UInt64 = 0
    private var softwareProgressAt: ContinuousClock.Instant = .now
    private var metersRequested = false
    private var meterGeneration: UInt64 = 0
    private var meterPermissionFeedback = MeterPermissionFeedback()
    private var quarantined:[String: any ApplicationAudioSession]=[:]
    private var recovery = RouteRecovery()
    private var isolationByApp: [String: RouteIsolation] = [:]
    private var attempts:[String:AttemptKey]=[:]
    private var appliedLayouts:[String:[UInt64]]=[:]
    private var previousFrames:[String:(UInt64,ContinuousClock.Instant)]=[:]
    private var idleSince:[String:ContinuousClock.Instant]=[:]
    private var orderingFreezeUntil: ContinuousClock.Instant?
    private var rescanNeeded=false
    private var retryNeeded = RouteRetry.none
    private var sleeping=false
    private var closed=false
    private var revision:UInt64=0
    private var sequence:UInt64=0
    private var sink:(@MainActor @Sendable (AudioSnapshot)->Void)?
    private let hardwareScanQueued = Mutex(false)
    private let notificationQueue=DispatchQueue(label:"com.aruistar.mixglide.hal-notifications")
    private var listeners:[(AudioObjectPropertyAddress,AudioObjectPropertyListenerBlock)]=[]

    func start(monitorHardware: Bool = true, sink:@escaping @MainActor @Sendable (AudioSnapshot)->Void) {
        guard !closed,self.sink==nil else { return }; self.sink=sink
        guard monitorHardware else { return }
        for selector in [kAudioHardwarePropertyDevices,kAudioHardwarePropertyDefaultOutputDevice,kAudioHardwarePropertyProcessObjectList] {
            var address=HAL.address(selector)
            let block:AudioObjectPropertyListenerBlock={ [weak self] _,_ in
                // This is a HAL property-notification callback, not the realtime IO callback.
                self?.enqueueHardwareScan()
            }
            if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),&address,notificationQueue,block)==noErr { listeners.append((address,block)) }
        }
    }
    func update(preferences:[String:Preference],enabled:Bool,revision:UInt64,scan:Bool,retry: RouteRetry = .none, ignored: Set<String> = []) {
        guard !closed,revision>=self.revision else { return }
        rescanNeeded = rescanNeeded || scan
        retryNeeded.merge(retry)
        guard intent.isCurrent(revision) else { return }
        if policy.ignored != ignored {
            policy.ignored = ignored
            rescanNeeded = true
            // Explicit opt-out releases even a held route if the next scan fails.
            for id in Array(sessions.keys) where policy.excludes(id) { retire(id) }
        }
        let preferences = preferences.filter { !ignored.contains($0.key) }
        for (id,p) in preferences where p.outputUID != self.preferences[id]?.outputUID { orderingFreezeUntil = now() + .seconds(2) }
        // Gain changes never clear a failed route; dragging a slider cannot repeat a permission/start failure.
        switch retryNeeded {
        case .all: for isolation in isolationByApp.values { isolation.retry() }
        case .apps(let ids): for id in ids { isolationByApp[id]?.retry() }
        case .none: break
        }
        recovery.reset(self.enabled != enabled ? .all : retryNeeded)
        // A completed reset ends that attempt. Re-customizing the same still-running
        // process must not inherit a lock from before the reset.
        for id in self.preferences.keys where preferences[id]?.customized != true && quarantined[id] == nil {
            attempts.removeValue(forKey: id)
            recovery.reset(.apps([id]))
        }
        self.preferences=preferences; self.enabled=enabled; self.revision=revision
        let shouldScan = rescanNeeded
        rescanNeeded = false
        retryNeeded = .none
        if shouldScan { refresh() }
        else {
            // An edit may promote a discovered idle row into the route list.
            refreshRoutingRows()
            reconcile()
        }
        publish()
    }
    // Scene changes are accepted against the audio owner's latest observation and never enter
    // the prepare/start path. Ordinary route reconciliation retains its existing rules.
    func commitVolumeScene(
        _ replacements: [String: Preference], expected: [String: Preference], routes: [String: VolumeSceneRoute],
        expectedRevision: UInt64, revision: UInt64, processing: Bool, restoring: Bool
    ) -> Bool {
        guard !closed, !sleeping, topologyKnown, outputInventoryKnown, globalError == nil, fatalError == nil,
              self.enabled == processing, self.revision == expectedRevision, !replacements.isEmpty,
              replacements.count == routes.count, expected.count == routes.count else { return false }

        var renderers: [(any ApplicationAudioSession, Float)] = []
        for (id, replacement) in replacements {
            guard let current = self.preferences[id], current == expected[id],
                  let route = routes[id], let app = discoveredApps.first(where: { $0.id == id }),
                  let device = devices.first(where: { $0.id == route.outputID }),
                  route.matches(app: app, preference: current, output: device),
                  device.profile.allowsRouting,
                  replacement.outputUID == current.outputUID, current.customized, replacement.customized
            else { return false }
            let decision = decideRoute(current, devices: devices, defaultID: defaultID)
            guard decision == (current.outputUID == nil ? .follow(device.id) : .explicit(device.id)),
                  current.outputUID != nil || backend.defaultOutput() == device.id,
                  let layout = try? backend.fingerprint(device),
                  layout.first == (device.profile == .duplexCandidate ? 1 : 0) else { return false }
            if !restoring && (replacement.volume > current.volume || (current.muted && !replacement.muted)) {
                return false
            }
            if processing {
                if current.outputUID == nil && replacement.gain > current.gain { return false }
                guard app.active, observations.rendering.contains(id), !recovery.failed.contains(id), quarantined[id] == nil,
                      let session = sessions[id], !session.isolationFailed, session.sourceMuteRequested, session.processes == route.processes,
                      session.outputID == route.outputID, session.outputUID == route.outputUID,
                      appliedLayouts[id] == layout, session.renderedFrames > 0
                else { return false }
                renderers.append((session, effectiveGain(replacement.gain, outputUID: session.outputUID)))
            } else if !restoring {
                return false
            }
        }

        guard intent.commit(revision, {
            for (id, replacement) in replacements { preferences[id] = replacement }
            for id in recovery.failed where replacements[id] == nil {
                // The scene did not change these attempts or their existing failure evidence.
                guard let notice = observations.notices[id], case let .failure(failureRevision, _, _) = notice.display,
                      failureRevision == expectedRevision else { continue }
                observations.notices[id] = retainedFailure(notice, sameAttempt: true, remainsFailed: true,
                                              revision: revision, selectedOutputUID: preferences[id]?.outputUID)
            }
            self.revision = revision
            for (session, gain) in renderers { session.setGain(gain) }
        }) else { return false }
        publish()
        return true
    }

    // All three HAL notifications require the same full inventory. Coalesce
    // only while queued, with no delay on the first notification.
    @discardableResult
    nonisolated func enqueueHardwareScan() -> Task<Void, Never>? {
        let schedule = hardwareScanQueued.withLock { queued in
            guard !queued else { return false }
            queued = true
            return true
        }
        guard schedule else { return nil }
        return Task { [weak self] in
            guard let self else { return }
            await self.hardwareChanged()
        }
    }

    private func hardwareChanged() {
        // Clear before reading HAL so a change during enumeration gets a follow-up.
        hardwareScanQueued.withLock { $0 = false }
        guard !closed, !sleeping else { return }
        refresh()
        publish()
    }

    func enableSoftwareOutput(uid: String, preference: SoftwareVolumePreference?) {
        guard !closed, softwareSession == nil, !sleeping, softwareCleanupFailure == nil else { return }
        let state = SoftwareOutputState(uid: uid, preference: preference)
        softwareOutput = state
        let selected = backend.defaultOutput()
        guard let softwareBackend = backend as? any SoftwareOutputBackend,
              topologyKnown, defaultID == selected,
              let output = devices.first(where: { $0.id == selected && $0.uid == uid }),
              output.profile == .stereo, quarantined.isEmpty else {
            stopSoftwareOutput(message: L10n.text("Software volume is unavailable for this output."))
            publish()
            return
        }
        do {
            guard try softwareBackend.supportsSoftwareOutput(output),
                  let selfProcess = softwareBackend.ownAudioProcess() else {
                stopSoftwareOutput(message: L10n.text("Software volume is unavailable for this output."))
                publish()
                return
            }
            softwareLayout = try backend.fingerprint(output)
            softwareSelfProcess = selfProcess
            let session = try softwareBackend.openSoftwareTap(excluding: softwareExclusions(), outputUID: uid)
            softwareSession = session
            // For capture verification, the tap leaves original playback running and renders silence.
            try session.start(output: output)
            softwareProgressAt = now()
            softwareFrames = 0
            scheduleSignalChecks(token: state.token)
        } catch {
            stopSoftwareOutput(message: L10n.text("Could not start software volume. Check System Audio Recording permission and try again."))
        }
        publish()
    }

    // Menu tracking can pause the panel's timer. Recheck on the audio actor,
    // using a fresh inventory and never carrying a deadline across retries.
    private func scheduleSignalChecks(token: SystemOutputToken) {
        let start = ContinuousClock.now
        verificationTask = Task { [weak self] in
            for delay in [Self.firstSignalCheck, Self.verificationTimeout] {
                do { try await Task.sleep(until: start + delay, clock: .continuous) }
                catch { return }
                await self?.checkSoftwareSignal(token: token)
            }
        }
    }

    private func checkSoftwareSignal(token: SystemOutputToken) {
        guard !closed, !sleeping, softwareOutput?.token == token, softwareOutput?.phase == .checking else { return }
        refresh()
        publish()
    }

    func disableSoftwareOutput(token: SystemOutputToken) {
        guard !closed, softwareOutput?.token == token, softwareCleanupFailure == nil else { return }
        stopSoftwareOutput()
        publish()
    }

    func changeSoftwareOutput(_ change: SystemOutputChange, token: SystemOutputToken) {
        guard !closed, var state = softwareOutput,
              let session = softwareSession, session.outputID == backend.defaultOutput(),
              (try? HAL.string(session.outputID, kAudioDevicePropertyDeviceUID)) == state.uid,
              state.apply(change, token: token) else { return }
        softwareOutput = state
        session.setGain(state.gain)
        applySoftwareGainToApplications(on: state.uid)
        publish()
    }

    private func softwareExclusions(adding processes: [AudioObjectID] = []) -> [AudioObjectID] {
        Set(sessions.values.flatMap(\.processes))
            .union(quarantined.values.flatMap(\.processes))
            .union(policy.excludedProcesses)
            .union(softwareSelfProcess.map { [$0] } ?? [])
            .union(processes).sorted()
    }

    private func updateSoftwareExclusions(adding processes: [AudioObjectID] = []) {
        guard let softwareSession else { return }
        do { try softwareSession.updateProcesses(softwareExclusions(adding: processes)) }
        catch { stopSoftwareOutput(message: L10n.text("Software volume stopped. The original output level may resume.")) }
    }

    private func onlyIndividuallyRoutedAudio(on output: AudioObjectID, excluding processes: [AudioObjectID]) -> Bool {
        let excluded = Set(processes)
        var routed = false
        for app in discoveredApps where app.active {
            if !app.processes.isEmpty && excluded.isSuperset(of: app.processes) {
                if sessions[app.id]?.outputID == output { routed = true }
            } else if !app.sourceDevicesKnown || app.sourceDevices.isEmpty || app.sourceDevices.contains(output) {
                // An unknown output or a new process might still supply the signal.
                return false
            }
        }
        return routed
    }

    private func reconcileSoftwareOutput() {
        guard let session = softwareSession, var state = softwareOutput else { return }
        guard let output = devices.first(where: { $0.id == session.outputID && $0.uid == state.uid }),
              output.profile == .stereo, defaultID == session.outputID, backend.defaultOutput() == session.outputID,
              (try? backend.fingerprint(output)) == softwareLayout,
              let softwareBackend = backend as? any SoftwareOutputBackend, softwareBackend.ownAudioProcess() == softwareSelfProcess,
              quarantined.isEmpty else {
            stopSoftwareOutput(reason: .deviceChanged, message: L10n.text("Software volume stopped. The original output level may resume."))
            return
        }
        let now = self.now()
        if state.phase == .checking {
            let elapsed = softwareProgressAt.duration(to: now)
            if session.nonzeroFrames > 0 {
                do {
                    try session.activateSoftwareOutput()
                    verificationTask?.cancel()
                    verificationTask = nil
                    state.phase = .active
                    softwareOutput = state
                    softwareFrames = session.renderedFrames
                    softwareProgressAt = now
                    session.setGain(state.gain)
                    applySoftwareGainToApplications(on: state.uid)
                } catch {
                    stopSoftwareOutput(message: L10n.text("Could not start software volume. Check System Audio Recording permission and try again."))
                }
            } else if elapsed >= Self.firstSignalCheck,
                      onlyIndividuallyRoutedAudio(on: output.id, excluding: session.processes) {
                finishWithoutSignal(.anotherApp)
            } else if elapsed >= Self.verificationTimeout {
                finishWithoutSignal(.noSignal)
            }
        } else if session.renderedFrames != softwareFrames {
            softwareFrames = session.renderedFrames
            softwareProgressAt = now
        } else {
            let hasUnmanagedOutput = discoveredApps.contains { app in
                app.active && app.sourceDevices.contains(output.id)
                    && app.processes.contains { !session.processes.contains($0) }
            }
            if !hasUnmanagedOutput { softwareProgressAt = now }
            else if softwareProgressAt.duration(to: now) >= .seconds(4) {
                stopSoftwareOutput(message: L10n.text("Software volume stopped. The original output level may resume."))
            }
        }
    }

    private func effectiveGain(_ gain: Float, outputUID: String?) -> Float {
        if let cleanup = softwareCleanupFailure, cleanup.uid == outputUID { return gain * cleanup.gain }
        return softwareOutput?.gain(forApplicationGain: gain, outputUID: outputUID) ?? gain
    }

    private func applySoftwareGainToApplications(on uid: String) {
        for (id, session) in sessions where session.outputUID == uid && quarantined[id] == nil {
            session.setGain(effectiveGain(preferences[id]?.gain ?? 1, outputUID: uid))
        }
    }

    private func finishWithoutSignal(_ requirement: SoftwareOutputState.PlaybackRequirement) {
        guard var state = softwareOutput, state.phase == .checking else { return }
        stopSoftwareOutput()
        guard softwareCleanupFailure == nil else { return }
        state.phase = .needsPlayback(requirement)
        softwareOutput = state
    }

    private func stopSoftwareOutput(reason: SoftwareOutputExit = .manual, message: String? = nil) {
        verificationTask?.cancel()
        verificationTask = nil
        let session = softwareSession
        let previous = softwareOutput
        softwareSession = nil
        softwareLayout = nil
        softwareSelfProcess = nil
        if let message { softwareOutput?.markUnavailable(message) }
        else { softwareOutput = nil }
        guard let session, let previous else { return }
        let released = reason.finish(fenceApplications: {
            fenceApplicationOutput(uid: previous.uid)
        }, release: { session.close() }, restoreApplicationGains: {
            if previous.phase == .active { applySoftwareGainToApplications(on: previous.uid) }
        })
        if !released {
            softwareCleanupFailure = (session, previous.uid, previous.phase == .active ? previous.gain : 1)
            softwareOutput = previous
            softwareOutput?.phase = .releaseUnconfirmed(L10n.text("Software volume could not release the output. Quit MixGlide to restore normal playback."))
        }
    }
    private func fenceApplicationOutput(uid: String) {
        for session in sessions.values where session.outputUID == uid { session.silenceOutput() }
    }

    func setMetersRequested(_ requested: Bool, generation: UInt64) {
        guard !closed, generation > meterGeneration else { return }
        let previouslyInUse = holdsAudioResources
        // A rapid reopen can supersede the queued close before it reaches this actor.
        if requested && metersRequested {
            stopMeters()
        }
        meterGeneration = generation
        metersRequested = requested
        meterPermissionFeedback = MeterPermissionFeedback()
        reconcileMeters()
        if previouslyInUse != holdsAudioResources { publish() }
    }

    // Count actual sessions, including held outputs and failed cleanup. A
    // preference, a visible app or a request alone does not open a tap.
    var holdsAudioResources: Bool {
        !sessions.isEmpty || !quarantined.isEmpty || softwareSession != nil
            || softwareCleanupFailure != nil || monitors.holdsAudioResources
    }

    func meterReadout(generation: UInt64, spectrumIDs: Set<String>) -> MeterReadout {
        guard !closed, !sleeping, metersRequested, generation == meterGeneration else { return MeterReadout() }
        var result = monitors.readout(spectrumIDs: spectrumIDs)
        for (id, session) in sessions {
            guard observations.rendering.contains(id), quarantined[id] == nil else {
                session.setMetering(false)
                continue
            }
            session.setMetering(true)
            result.collect(session, id: id, spectrum: spectrumIDs.contains(id))
        }
        result.showPermissionGuidance = meterPermissionFeedback.needsGuidance(
            activity: processOutputActivity, monitoring: monitors.hasStream || monitors.startFailed,
            receivedSamples: !result.peaks.isEmpty, at: .now
        )
        return result
    }

    private func reconcileMeters() {
        guard metersRequested, !sleeping, topologyKnown else {
            stopMeters()
            return
        }
        let routedProcesses = Set(discoveredApps.lazy.filter {
            self.enabled && self.preferences[$0.id]?.customized == true
        }.flatMap(\.processes)).union(sessions.values.flatMap(\.processes))
                                .union(quarantined.values.flatMap(\.processes))
        monitors.reconcile(discoveredApps, excluding: routedProcesses)
    }

    private func stopMeters() {
        monitors.stop()
        for session in sessions.values { session.setMetering(false) }
    }

    func setSleeping(_ value:Bool) {
        guard !closed else { return }; sleeping=value; observations.rendering.removeAll()
        if value {
            if softwareSession != nil {
                stopSoftwareOutput(reason: .interrupted, message: L10n.text("Software volume stopped. The original output level may resume."))
            }
            meterPermissionFeedback = MeterPermissionFeedback()
            reconcileMeters()
            processOutputActivity = nil
            for (id,s) in sessions {
                do { try s.hold(); observations.notices[id] = .init(L10n.text("Sleeping · source mute requested")) }
                catch { fail(id,error) }
            }
        } else { recovery.reset(.all); refresh() }
        publish()
    }
    private var hasUnverifiedAudioStart: Bool {
        enabled && !sleeping && apps.contains { app in
            guard app.controllable, !app.processes.isEmpty, preferences[app.id]?.customized == true,
                  !observations.rendering.contains(app.id), let notice = observations.notices[app.id],
                  case let .failure(failureRevision, _, .authorizationUnverified) = notice.display else { return false }
            return failureRevision == revision
        }
    }

    private func publish() {
        sequence &+= 1
        let uncertain = !topologyKnown || awaitingDefaultScan || sourceMembershipUnknown || fatalError != nil
            || recovery.failed.contains(where: { id in preferences[id]?.customized == true })
            || sessions.contains(where: { id, session in session.outputID != 0 && !observations.rendering.contains(id) })
        // Do not erase the failure revision, output identity or authorization
        // evidence needed by retainedFailure when discovery succeeds again.
        var publishedRoutes = observations
        if !topologyKnown { publishedRoutes.inventoryUnavailable(for: preferences.keys) }
        let snapshot = AudioSnapshot(revision: revision, sequence: sequence, policy: policy, discoveryKnown: topologyKnown,
                                     apps: includeInactiveDiscovery(apps, discovered: discoveredApps),
                                     devices: devices, outputInventoryKnown: outputInventoryKnown, sleeping: sleeping,
                                     processOutputActivity: processOutputActivity,
                                     hasUnverifiedAudioStart: hasUnverifiedAudioStart, holdsAudioResources: holdsAudioResources,
                                     defaultID: defaultID,
                                     routes: publishedRoutes, softwareOutput: softwareOutput, error: fatalError ?? globalError,
                                     routeStateUncertain: uncertain)
        if let sink { Task { @MainActor in sink(snapshot) } }
    }
    private func refresh() {
        // Wake always reads a fresh inventory before resuming held routes.
        guard !sleeping else { return }
        outputInventoryKnown = false
        do {
            let outputs = try backend.devices()
            let nextDefault = backend.defaultOutput()
            let instant = now()
            // Let a newly selected Bluetooth endpoint settle without delaying
            // speakers or an already playing route. Use the regular scan loop.
            var pending: [String: ContinuousClock.Instant] = [:]
            for device in outputs where device.isBluetooth {
                if !devices.contains(device) || (device.id == nextDefault && nextDefault != defaultID) {
                    pending[device.uid] = instant + .milliseconds(450)
                } else if let deadline = bluetoothReadyAfter[device.uid], deadline > instant {
                    pending[device.uid] = deadline
                }
            }
            bluetoothReadyAfter = pending
            devices = outputs.filter { AudioManagementPolicy.supportsVolumeControl($0.uid) }
            defaultID = nextDefault
            globalError = nil
            outputInventoryKnown = true
            var observedObjects: Set<AudioObjectID> = []
            let observationBegan = ContinuousClock.now
            let inventory = try backend.apps(cache: &ownerCache, liveObjects: &observedObjects)
            policy.observe(inventory, devices: outputs, live: observedObjects)
            awaitingDefaultScan = false
            let discovered = inventory.filter { !policy.excludes($0.id) }
            // A confirmed protected path is different from a missing process.
            for id in Array(sessions.keys) where policy.excludes(id) { retire(id) }
            detachReassignedProcesses(in: inventory, live: observedObjects)
            processOutputActivity = ProcessOutputActivity(apps: discovered, observedAt: observationBegan)
            discoveredApps = discovered
            // A process now assigned to an excluded owner is no longer a
            // missing member of its previous app's tap.
            liveObjects = observedObjects.subtracting(policy.excludedProcesses)
            topologyKnown = true
            refreshRoutingRows()
            reconcile(freshScan: true)
        } catch {
            if softwareSession != nil {
                stopSoftwareOutput(reason: .interrupted, message: L10n.text("Software volume stopped. The original output level may resume."))
            }
            processOutputActivity = nil
            topologyKnown = false
            reconcileMeters()
            discoveredApps = []
            liveObjects = nil
            globalError=L10n.text("Device state is unknown: %@",error.localizedDescription)
            observations.rendering.removeAll()
            for (id, session) in sessions {
                do { try session.hold() }
                catch { recordHoldFailure(id, session, error) }
            }
        }
    }
    // An object can stay live while its reported app changes. Detach it before
    // routing any new owner, regardless of row order. Missing or unresolved
    // owners still need the previous source mute until discovery recovers.
    private func detachReassignedProcesses(in inventory: [AudioApp], live: Set<AudioObjectID>) {
        guard !sessions.isEmpty else { return }
        var owners: [AudioObjectID: String] = [:]
        for app in inventory where app.hasResolvedOwner {
            for process in app.processes { owners[process] = app.id }
        }
        for (id, session) in sessions where quarantined[id] == nil {
            let moved = Set(session.processes.filter { process in
                guard let owner = owners[process] else { return false }
                return owner != id
            })
            guard !moved.isEmpty else { continue }
            let remaining = session.processes.filter { live.contains($0) && !moved.contains($0) }
            guard !remaining.isEmpty else { retire(id); continue }
            do {
                try session.updateProcesses(remaining)
            } catch {
                // Never close a tap that is still protecting another member.
                // The conflicting route waits until a fresh scan can detach it.
                do { try session.hold() }
                catch { recordHoldFailure(id, session, error) }
            }
        }
    }

    private func hasConflictingTap(for app: AudioApp) -> Bool {
        func overlaps(_ id: String, _ session: any ApplicationAudioSession) -> Bool {
            id != app.id && session.processes.contains(where: app.processes.contains)
        }
        return sessions.contains { overlaps($0.key, $0.value) }
            || quarantined.contains { overlaps($0.key, $0.value) }
    }

    private func refreshRoutingRows() {
        let oldOrder=Dictionary(uniqueKeysWithValues:apps.enumerated().map { ($0.element.id,$0.offset) })
        let freeze = orderingFreezeUntil.map { now() < $0 } ?? false
        apps=routingApps(discoveredApps, preferences: preferences).sorted {
            if freeze {
                let left = oldOrder[$0.id] ?? Int.max
                let right = oldOrder[$1.id] ?? Int.max
                if left != right { return left < right }
            }
            if $0.active != $1.active { return $0.active }
            let comparison = $0.name.localizedStandardCompare($1.name)
            return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
        }
    }
    private func retire(_ id:String) {
        guard let session=sessions.removeValue(forKey:id) else { return }
        if session.close() {
            quarantined.removeValue(forKey:id)
            if quarantined.isEmpty { fatalError = nil }
        } else {
            quarantined[id]=session
            fatalError=L10n.text("Audio cleanup could not be confirmed. Quit MixGlide before starting another route. %@",session.cleanupError?.localizedDescription ?? "")
        }
        previousFrames.removeValue(forKey:id); appliedLayouts.removeValue(forKey:id); idleSince.removeValue(forKey:id)
    }
    // A prepared route is silent until both the hardware and the user's intent
    // still match. Normal starts and watchdog restarts must pass the same gates.
    private func startRoute(_ session: any ApplicationAudioSession, for id: String, output: OutputDevice,
                            followsSystem: Bool, layout: [UInt64], gain: Float) throws -> Bool {
        guard intent.isCurrent(revision), quarantined.isEmpty else {
            try session.hold()
            return false
        }
        try session.start(output: output)
        if session.isolationFailed {
            throw HALFailure.isolation
        }
        guard session.outputID == output.id, session.outputUID == output.uid,
              session.sourceMuteRequested, try backend.fingerprint(output) == layout else {
            throw HALFailure(operation: L10n.text("Output changed during audio startup"), code: -34)
        }
        if followsSystem && backend.defaultOutput() != output.id {
            // Default changes are transient. Recording a failure here would
            // lock this route if the same device returns before the next scan.
            try holdForDefaultScan(session, id: id)
            return false
        }
        guard try intent.finishPreparation(revision, activate: { session.setGain(gain) },
                                           discard: { try session.hold() }) else { return false }
        recovery.started(id)
        appliedLayouts[id] = layout
        previousFrames[id] = (0, now())
        return true
    }

    private func holdForDefaultScan(_ session: any ApplicationAudioSession, id: String) throws {
        awaitingDefaultScan = true
        try session.hold()
        observations.notices[id] = .init(L10n.text("Switching output · playback is not verified"), display: .transition)
    }

    private func reconcile(freshScan: Bool = false) {
        guard !sleeping else { return }; observations.rendering.removeAll()
        reconcileSoftwareOutput()
        defer { updateSoftwareExclusions() }
        sourceMembershipUnknown = false
        let wanted=Set(apps.filter { preferences[$0.id]?.customized==true && !$0.processes.isEmpty }.map(\.id))
        // A missing process in a scan is insufficient proof it exited. Preserve
        // the existing tap and silence its playback path until discovery recovers.
        for id in Array(sessions.keys) where !enabled || !wanted.contains(id) {
            // A failed scan already held every session. An edit cannot prove
            // the source exited, and closing the tap could restore full volume.
            if !topologyKnown && enabled && preferences[id]?.customized == true {
                sourceMembershipUnknown = true
                continue
            }
            if let session = sessions[id],
               retainUnresolvedTap(enabled: enabled, preference: preferences[id], tracked: session.processes, live: liveObjects) {
                sourceMembershipUnknown = true
                if quarantined[id] == nil {
                    do { try session.hold() }
                    catch { recordHoldFailure(id, session, error) }
                }
            } else if intent.isCurrent(revision) { retire(id) }
        }
        reconcileMeters()
        guard topologyKnown else { return }
        for app in apps {
            let p=preferences[app.id] ?? Preference(name:app.name,appPath:app.url?.path)
            guard app.controllable else { observations.notices[app.id] = .init(L10n.text("Host app is unknown · this helper is not controlled")); continue }
            if hasConflictingTap(for: app) {
                sourceMembershipUnknown = true
                // An existing route only covers part of the receiving app.
                // Do not keep playing it at a stale gain during a handoff.
                if let session = sessions[app.id], session.outputID != 0, quarantined[app.id] == nil {
                    do { try session.hold() }
                    catch { recordHoldFailure(app.id, session, error); continue }
                }
                observations.notices[app.id] = .init(L10n.text("Audio source changed apps. Waiting for the previous route to release it."), display: .safetyDetail)
                continue
            }
            guard p.customized else {
                let names=app.sourceDevices.compactMap { id in devices.first(where:{$0.id==id})?.name }.sorted()
                observations.notices[app.id] = .init(names.isEmpty ? L10n.text("Original app playback path") : L10n.text("Original output: %@",ListFormatter.localizedString(byJoining:names)))
                continue
            }
            guard enabled else { observations.notices[app.id] = .init(L10n.text("Saved · processing is off"), display: .processingOff); continue }
            guard !app.processes.isEmpty else { observations.notices[app.id] = .init(L10n.text("Saved · waiting for the app to start"), display: .waitingForApp); continue }
            let decision=decideRoute(p,devices:devices,defaultID:defaultID)
            let target:AudioObjectID
            switch decision { case .follow(let id),.explicit(let id):target=id; case .wait:target=0 }
            let output=devices.first(where:{$0.id==target})
            let layout:(Result<[UInt64],Error>)=Result { try output.map(backend.fingerprint) ?? [] }
            let selected = output ?? devices.first { device in
                p.outputUID.map { $0 == device.uid } ?? (device.id == defaultID)
            }
            let key = AttemptKey(processes: app.processes.sorted(), route: decision, selectedUID: p.outputUID,
                                 uid: selected?.uid, deviceID: selected?.id,
                                 layout: (try? layout.get()) ?? [], active: app.active)
            let previous = attempts[app.id]
            // Changing format, a failed fingerprint read or pausing playback
            // must not buy another burst of starts on the same endpoint.
            let sameEndpoint = previous?.deviceID == key.deviceID && previous?.uid == key.uid
                && previous?.selectedUID == key.selectedUID
            let sameAttempt = previous == key || (sameEndpoint && recovery.hasBackoff(app.id))
            if !sameAttempt { recovery.reset(.apps([app.id])) }
            if let notice = observations.notices[app.id] {
                // Changes to another row or to gain do not restart an unchanged failed attempt.
                observations.notices[app.id] = retainedFailure(notice, sameAttempt: sameAttempt,
                                                  remainsFailed: recovery.failed.contains(app.id), revision: revision,
                                                  selectedOutputUID: p.outputUID)
            }
            attempts[app.id]=key
            if freshScan, app.active, output != nil, quarantined.isEmpty, intent.isCurrent(revision) {
                recovery.resumeIfDue(app.id, now: now())
            }
            guard !recovery.failed.contains(app.id), quarantined[app.id] == nil else { continue }
            guard intent.isCurrent(revision) else { continue }
            var failureEvidence: RouteNotice.FailureEvidence = .unspecified
            var stage = RouteFailureInfo.Stage.hold
            do {
                let s: any ApplicationAudioSession
                if let existing=sessions[app.id] {
                    s=existing
                    let unclassified = Set(s.processes).subtracting(app.processes).intersection(liveObjects ?? [])
                    if !unclassified.isEmpty {
                        sourceMembershipUnknown = true
                        try s.hold()
                        observations.notices[app.id] = .init(L10n.text("Process membership is unknown · old source mute requested"))
                        continue
                    }
                    if s.processes != app.processes.sorted() { updateSoftwareExclusions(adding: app.processes) }
                    do { try s.updateProcesses(app.processes) }
                    catch {
                        // Holding an old tap does not confirm the new helper is muted.
                        try? s.hold()
                        recordHoldFailure(app.id, s, error)
                        continue
                    }
                }
                else {
                    guard shouldManageRoute(app, preference: p) || shouldHoldInactiveSource(app, preference: p) else {
                        observations.notices[app.id] = .init(L10n.text("Saved · waiting for the app to start"), display: .waitingForApp)
                        continue
                    }
                    updateSoftwareExclusions(adding: app.processes)
                    failureEvidence = .authorizationUnverified
                    stage = .capture
                    s = try backend.openApplicationTap(processes: app.processes)
                    if isolationByApp[app.id] == nil { isolationByApp[app.id] = RouteIsolation() }
                    s.isolation = isolationByApp[app.id]
                    stage = .hold
                    failureEvidence = .unspecified
                    sessions[app.id] = s
                }
                if s.isolationFailed, let uid = s.outputUID {
                    s.isolation?.block(uid)
                }
                guard let output else {
                    try s.hold()
                    if let selected, selected.isBluetooth && selected.profile == .inputStreams {
                        observations.notices[app.id] = .init(L10n.text("Bluetooth input and output share this device. App mixing is unavailable · source mute requested"))
                    } else if let reason = selected?.profile.reason {
                        observations.notices[app.id] = .init(L10n.text("%@ · source mute requested", reason))
                    } else {
                        observations.notices[app.id] = .init(L10n.text("Device unavailable · source mute requested"), display: .missingOutputHeld)
                    }
                    continue
                }
                if p.outputUID == nil && (awaitingDefaultScan || backend.defaultOutput() != output.id) {
                    // A slider edit can run before the default-output notification.
                    // Fence the old endpoint until a fresh scan resolves the new one.
                    try holdForDefaultScan(s, id: app.id)
                    continue
                }
                if output.profile == .duplexCandidate, s.isolation?.allows(output.uid) == false {
                    stage = .outputStart
                    throw HALFailure.isolation
                }
                if bluetoothReadyAfter[output.uid] != nil, s.outputID != output.id || s.outputUID != output.uid {
                    if s.outputID != 0 || !s.sourceMuteRequested { try s.hold() }
                    observations.notices[app.id] = .init(L10n.text("Connecting Bluetooth audio · source mute requested"))
                    continue
                }
                stage = .layout
                let currentLayout = try layout.get()
                stage = .hold
                let gain = effectiveGain(p.gain, outputUID: output.uid)
                let needsOutputStart = s.outputID != target || s.outputUID != output.uid || appliedLayouts[app.id] != currentLayout
                if !app.active {
                    let began = idleSince[app.id] ?? now()
                    idleSince[app.id] = began
                    // The grace period keeps a current output alive; it never starts a new one.
                    if needsOutputStart || now() - began >= .seconds(2) {
                        try s.hold()
                        observations.notices[app.id] = .init(L10n.text("Paused · output released, source mute requested"))
                        continue
                    }
                } else { idleSince.removeValue(forKey:app.id) }
                if needsOutputStart {
                    stage = .outputStart
                    guard try startRoute(s, for: app.id, output: output, followsSystem: p.outputUID == nil,
                                         layout: currentLayout, gain: gain) else { continue }
                } else {
                    guard intent.commit(revision, { s.setGain(gain) }) else { continue }
                }
                stage = .rendering
                let frames=s.renderedFrames
                if let previous=previousFrames[app.id],frames==previous.0,now() - previous.1 > .seconds(4),app.active {
                    if !recovery.hasAttempted(app.id), quarantined.isEmpty, intent.isCurrent(revision) {
                        recovery.recordAttempt(app.id)
                        try s.hold()
                        guard try startRoute(s, for: app.id, output: output, followsSystem: p.outputUID == nil,
                                             layout: currentLayout, gain: gain) else { continue }
                        observations.notices[app.id] = .init(L10n.text("Recovering audio IO · playback is not verified"), display: .transition); continue
                    }
                    // A global block can prevent recovery from being attempted at all.
                    let attemptedRecovery = recovery.hasAttempted(app.id)
                    if attemptedRecovery && intent.isCurrent(revision) { failureEvidence = .confirmedRoute }
                    let reason = attemptedRecovery ? L10n.text("No rendered frames for 4 seconds after one recovery attempt")
                        : L10n.text("No rendered frames for 4 seconds")
                    throw HALFailure(operation: reason, code: -20)
                }
                if previousFrames[app.id]?.0 != frames { previousFrames[app.id]=(frames,now()) }
                if frames>0 {
                    observations.rendering.insert(app.id)
                    observations.notices[app.id] = .init(L10n.text("Rendering to %@ · device playback is not verified",output.name))
                } else { observations.notices[app.id] = .init(L10n.text("Starting · no output frames observed"), display: .transition) }
            } catch {
                if (error as? HALFailure)?.code == RouteFailureInfo.isolationCode, let output {
                    isolationByApp[app.id]?.block(output.uid)
                    stage = .outputStart
                }
                fail(app.id, error, evidence: failureEvidence, stage: stage)
            }
        }
    }
    private func recordHoldFailure(_ id: String, _ session: any ApplicationAudioSession, _ error: Error) {
        observations.rendering.remove(id)
        recovery.recordFailure(id)
        if session.cleanupError != nil {
            // Do not call close() here: it also destroys the source-muting tap.
            quarantined[id] = session
            fatalError=L10n.text("Audio cleanup could not be confirmed. Quit MixGlide before starting another route. %@", session.cleanupError?.localizedDescription ?? "")
        }
        observations.notices[id] = .init(L10n.text("Processing and source mute failed: %@ Original playback may continue.", routeErrorDetail(error)),
                             display: .safetyDetail,
                             failure: .init(stage: .hold, code: (error as? HALFailure)?.code, retryPending: false))
    }

    private func fail(_ id: String, _ error: Error, evidence: RouteNotice.FailureEvidence = .unspecified,
                      stage: RouteFailureInfo.Stage = .hold) {
        let failure = error as? HALFailure
        recovery.recordFailure(id)
        let retry = (stage == .layout || stage == .outputStart) && quarantined.isEmpty
            && sessions[id]?.cleanupError == nil && intent.isCurrent(revision)
            && (failure.map { recovery.schedule(id, code: $0.code, now: now()) } ?? false)
        let info = RouteFailureInfo(stage: stage, code: failure?.code, retryPending: retry)
        let transient = failure.map { RouteRecovery.transient($0.code) } ?? false
        let displayEvidence = failure?.presentationOperation != nil && !transient ? .authorizationUnverified : evidence
        let display = RouteNotice.Display.failure(revision: revision, selectedOutputUID: preferences[id]?.outputUID,
                                                 evidence: displayEvidence)
        let detail = routeErrorDetail(error)
        observations.rendering.remove(id)
        guard let session = sessions[id] else {
            observations.notices[id] = .init(L10n.text("Not applied: %@ Original playback may continue.", detail),
                                 display: display, safetyEvidence: .originalPlaybackMayContinue, failure: info)
            return
        }
        let explicitRoute = enabled && preferences[id]?.outputUID != nil
        if session.cleanupError != nil {
            if explicitRoute, !session.sourceMuteRequested { try? session.requestSourceMute() }
            recordHoldFailure(id, session, error)
            return
        }
        if session.sourceMuteRequested || explicitRoute {
            do {
                try session.hold()
                observations.notices[id] = .init(L10n.text("Processing paused: %@ Source mute requested; restore defaults manually if needed.", detail),
                                     display: display, safetyEvidence: .sourceMuteRequested, failure: info)
            } catch { recordHoldFailure(id, session, error) }
        } else {
            if intent.isCurrent(revision) { retire(id) }
            else { session.silenceOutput() }
            observations.notices[id] = .init(L10n.text("Not applied: %@ Original playback may continue.", detail),
                                 display: display, safetyEvidence: .originalPlaybackMayContinue, failure: info)
        }
    }
    private func routeErrorDetail(_ error: Error) -> String {
        guard let failure = error as? HALFailure else { return error.localizedDescription }
        return L10n.text("%1$@: error %2$d (0x%3$@).", failure.presentationOperation ?? failure.operation,
                         failure.code, String(UInt32(bitPattern: failure.code), radix: 16))
    }

    func shutdown() {
        guard !closed else { return }; closed=true
        stopSoftwareOutput(reason: .shutdown)
        if let cleanup = softwareCleanupFailure {
            fenceApplicationOutput(uid: cleanup.uid)
            _ = cleanup.session.close()
        }
        monitors.shutdown()
        for session in sessions.values { session.setMetering(false) }
        for (var address,block) in listeners { AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),&address,notificationQueue,block) }
        listeners.removeAll(); sink=nil
        for id in Array(sessions.keys) { retire(id) }
        for session in quarantined.values { _ = session.close() }
        // A session still uncertain retains its callback memory until process exit.
    }
}
