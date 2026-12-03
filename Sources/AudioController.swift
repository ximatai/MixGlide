import Foundation
import CoreAudio

struct AudioSnapshot: Sendable {
    var revision: UInt64
    var sequence: UInt64
    var apps: [AudioApp]
    var devices: [OutputDevice]
    var outputInventoryKnown: Bool
    var sleeping: Bool
    var processOutputActivity: ProcessOutputActivity?
    var hasUnverifiedAudioStart: Bool
    var defaultID: AudioObjectID
    var statuses: [String: RouteNotice]
    // Observed output-buffer rendering, never proof of acoustic playback.
    var activeRouteIDs: Set<String>
    var error: String?
    var routeStateUncertain: Bool
}
private struct AttemptKey: Equatable {
    var processes:[AudioObjectID]
    var route:RouteDecision
    var uid:String?
    var layout:[UInt64]
    var active:Bool
}
// The only owner of listeners, device discovery, routing state and all tap/aggregate handles.
// Resource transitions contain no await; a transition cannot interleave with another transition.
actor AudioController {
    private let intent: RouteRevision

    init(intent: RouteRevision) { self.intent = intent }

    private var apps:[AudioApp]=[]
    private var discoveredApps:[AudioApp]=[]
    private var processOutputActivity: ProcessOutputActivity?
    private var ownerCache:[AudioObjectID:CachedProcessOwner]=[:]
    private var devices:[OutputDevice]=[]
    private var preferences:[String:Preference]=[:]
    private var outputInventoryKnown = false
    private var statuses: [String: RouteNotice] = [:]
    private var activeRouteIDs:Set<String>=[]
    private var enabled=false
    private var defaultID:AudioObjectID=0
    private var liveObjects: Set<AudioObjectID>?
    private var topologyKnown = false
    private var sourceMembershipUnknown = false
    private var globalError:String?
    private var fatalError:String?
    private var sessions:[String:TapSession]=[:]
    private var quarantined:[String:TapSession]=[:]
    private var failed:Set<String>=[]
    private var attempts:[String:AttemptKey]=[:]
    private var appliedLayouts:[String:[UInt64]]=[:]
    private var recoveryCount:[String:Int]=[:]
    private var previousFrames:[String:(UInt64,Date)]=[:]
    private var idleSince:[String:Date]=[:]
    private var orderingFreezeUntil=Date.distantPast
    private var rescanNeeded=false
    private var retryNeeded=false
    private var sleeping=false
    private var closed=false
    private var revision:UInt64=0
    private var sequence:UInt64=0
    private var sink:(@MainActor @Sendable (AudioSnapshot)->Void)?
    private let notificationQueue=DispatchQueue(label:"local.appmixer.hal-notifications")
    private var listeners:[(AudioObjectPropertyAddress,AudioObjectPropertyListenerBlock)]=[]

    func start(sink:@escaping @MainActor @Sendable (AudioSnapshot)->Void) {
        guard !closed,self.sink==nil else { return }; self.sink=sink
        for selector in [kAudioHardwarePropertyDevices,kAudioHardwarePropertyDefaultOutputDevice,kAudioHardwarePropertyProcessObjectList] {
            var address=HAL.address(selector)
            let block:AudioObjectPropertyListenerBlock={ [weak self] _,_ in
                // This is a HAL property-notification callback, not the realtime IO callback.
                Task { await self?.hardwareChanged() }
            }
            if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),&address,notificationQueue,block)==noErr { listeners.append((address,block)) }
        }
    }
    func update(preferences:[String:Preference],enabled:Bool,revision:UInt64,scan:Bool,retry:Bool=false) {
        guard !closed,revision>=self.revision else { return }
        rescanNeeded = rescanNeeded || scan
        retryNeeded = retryNeeded || retry
        guard intent.isCurrent(revision) else { return }
        for (id,p) in preferences where p.outputUID != self.preferences[id]?.outputUID { orderingFreezeUntil=Date().addingTimeInterval(2) }
        // Gain changes never clear a failed route; dragging a slider cannot repeat a permission/start failure.
        if retryNeeded || self.enabled != enabled { failed.removeAll(); recoveryCount.removeAll() }
        self.preferences=preferences; self.enabled=enabled; self.revision=revision
        let shouldScan = rescanNeeded
        rescanNeeded = false
        retryNeeded = false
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

        var renderers: [(TapSession, Float)] = []
        for (id, replacement) in replacements {
            guard let current = self.preferences[id], current == expected[id],
                  let route = routes[id], let app = discoveredApps.first(where: { $0.id == id }),
                  let device = devices.first(where: { $0.id == route.outputID }),
                  route.matches(app: app, preference: current, output: device),
                  !device.hasPhysicalInput,
                  replacement.outputUID == current.outputUID, current.customized, replacement.customized
            else { return false }
            let decision = decideRoute(current, devices: devices, defaultID: defaultID)
            guard decision == (current.outputUID == nil ? .follow(device.id) : .explicit(device.id)),
                  current.outputUID != nil || HAL.defaultOutput() == device.id,
                  let layout = try? fingerprint(device), layout.first == 0 else { return false }
            if !restoring && (replacement.volume > current.volume || (current.muted && !replacement.muted)) {
                return false
            }
            if processing {
                if current.outputUID == nil && replacement.gain > current.gain { return false }
                guard app.active, activeRouteIDs.contains(id), !failed.contains(id), quarantined[id] == nil,
                      let session = sessions[id], session.sourceMuteRequested, session.processes == route.processes,
                      session.outputID == route.outputID, session.outputUID == route.outputUID,
                      appliedLayouts[id] == layout, session.renderedFrames > 0
                else { return false }
                renderers.append((session, replacement.gain))
            } else if !restoring {
                return false
            }
        }

        guard intent.commit(revision, {
            for (id, replacement) in replacements { preferences[id] = replacement }
            for id in failed where replacements[id] == nil {
                // The scene did not change these attempts or their existing failure evidence.
                guard let notice = statuses[id], case let .failure(failureRevision, _, _) = notice.display,
                      failureRevision == expectedRevision else { continue }
                statuses[id] = retainedFailure(notice, sameAttempt: true, remainsFailed: true,
                                              revision: revision, selectedOutputUID: preferences[id]?.outputUID)
            }
            self.revision = revision
            for (session, gain) in renderers { session.setGain(gain) }
        }) else { return false }
        publish()
        return true
    }

    private func hardwareChanged() { guard !closed else { return }; refresh(); publish() }
    func setSleeping(_ value:Bool) {
        guard !closed else { return }; sleeping=value; activeRouteIDs.removeAll()
        if value {
            processOutputActivity = nil
            for (id,s) in sessions {
                do { try s.hold(); statuses[id] = .init(L10n.text("Sleeping · source mute requested")) }
                catch { fail(id,error) }
            }
        } else { failed.removeAll(); recoveryCount.removeAll(); refresh() }
        publish()
    }
    private func publish() {
        sequence &+= 1
        let uncertain = !topologyKnown || sourceMembershipUnknown || fatalError != nil
            || failed.contains(where: { id in preferences[id]?.customized == true })
            || sessions.contains(where: { id, session in session.outputID != 0 && !activeRouteIDs.contains(id) })
        let hasUnverifiedAudioStart = enabled && !sleeping && apps.contains { app in
            guard app.controllable, !app.processes.isEmpty, preferences[app.id]?.customized == true,
                  !activeRouteIDs.contains(app.id), let notice = statuses[app.id],
                  case let .failure(failureRevision, _, .authorizationUnverified) = notice.display else { return false }
            return failureRevision == revision
        }
        let snapshot = AudioSnapshot(revision: revision, sequence: sequence,
                                     apps: includeInactiveDiscovery(apps, discovered: discoveredApps),
                                     devices: devices, outputInventoryKnown: outputInventoryKnown, sleeping: sleeping,
                                     processOutputActivity: processOutputActivity,
                                     hasUnverifiedAudioStart: hasUnverifiedAudioStart, defaultID: defaultID, statuses: statuses,
                                     activeRouteIDs: activeRouteIDs, error: fatalError ?? globalError,
                                     routeStateUncertain: uncertain)
        if let sink { Task { @MainActor in sink(snapshot) } }
    }
    private func refresh() {
        outputInventoryKnown = false
        do {
            devices=try HAL.devices(); defaultID=HAL.defaultOutput(); globalError=nil
            outputInventoryKnown = true
            var observedObjects: Set<AudioObjectID> = []
            let observationBegan = ContinuousClock.now
            let discovered=try HAL.apps(cache:&ownerCache, liveObjects:&observedObjects)
            processOutputActivity = sleeping ? nil : ProcessOutputActivity(apps: discovered, observedAt: observationBegan)
            discoveredApps = discovered
            liveObjects = observedObjects
            topologyKnown = true
            refreshRoutingRows()
            reconcile()
        } catch {
            processOutputActivity = nil
            topologyKnown = false
            discoveredApps = []
            liveObjects = nil
            globalError=L10n.text("Device state is unknown: %@",error.localizedDescription)
            activeRouteIDs.removeAll()
            for id in preferences.keys { statuses[id] = .init(L10n.text("Device state unknown · playback not verified"), display: .inventoryUnknown) }
            for (id, session) in sessions {
                do { try session.hold() }
                catch { recordHoldFailure(id, session, error) }
            }
        }
    }
    private func refreshRoutingRows() {
        let oldOrder=Dictionary(uniqueKeysWithValues:apps.enumerated().map { ($0.element.id,$0.offset) })
        let freeze=Date()<orderingFreezeUntil
        apps=visibleAudioApps(discoveredApps, preferences: preferences, pinned: [:]).sorted {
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
    private func fingerprint(_ output:OutputDevice) throws->[UInt64] {
        guard try HAL.string(output.id, kAudioDevicePropertyDeviceUID) == output.uid,
              try HAL.value(output.id, kAudioDevicePropertyDeviceIsAlive, UInt32(0)) == 1 else {
            throw HALFailure(operation:L10n.text("Output identity changed before audio start"),code:-32)
        }
        var result:[UInt64]=[UInt64(try HAL.ids(output.id,kAudioDevicePropertyStreams,scope:kAudioDevicePropertyScopeInput).count)]
        for stream in try HAL.ids(output.id,kAudioDevicePropertyStreams,scope:kAudioDevicePropertyScopeOutput) {
            let f=try HAL.streamFormat(stream)
            result += [UInt64(stream),f.mSampleRate.bitPattern,UInt64(f.mFormatID),UInt64(f.mFormatFlags),UInt64(f.mBytesPerFrame),UInt64(f.mFramesPerPacket),UInt64(f.mBytesPerPacket),UInt64(f.mChannelsPerFrame),UInt64(f.mBitsPerChannel)]
        }
        return result
    }
    private func retire(_ id:String) {
        guard let session=sessions.removeValue(forKey:id) else { return }
        if session.close() {
            quarantined.removeValue(forKey:id)
            if quarantined.isEmpty { fatalError = nil }
        } else {
            quarantined[id]=session
            fatalError=L10n.text("Audio cleanup could not be confirmed. Quit AppMixer before starting another route. %@",session.cleanupError?.localizedDescription ?? "")
        }
        previousFrames.removeValue(forKey:id); appliedLayouts.removeValue(forKey:id); idleSince.removeValue(forKey:id)
    }
    private func reconcile() {
        guard !sleeping else { return }; activeRouteIDs.removeAll()
        sourceMembershipUnknown = false
        let wanted=Set(apps.filter { preferences[$0.id]?.customized==true && !$0.processes.isEmpty }.map(\.id))
        // A missing process in a scan is insufficient proof it exited. Preserve
        // the old explicit tap and silence its playback path until discovery recovers.
        for id in Array(sessions.keys) where !enabled || !wanted.contains(id) {
            if let session = sessions[id],
               retainExplicitTap(enabled: enabled, preference: preferences[id], tracked: session.processes, live: liveObjects) {
                sourceMembershipUnknown = true
                if quarantined[id] == nil {
                    do { try session.hold() }
                    catch { recordHoldFailure(id, session, error) }
                }
            } else if intent.isCurrent(revision) { retire(id) }
        }
        guard topologyKnown else { return }
        for app in apps {
            let p=preferences[app.id] ?? Preference(name:app.name,appPath:app.url?.path)
            guard app.controllable else { statuses[app.id] = .init(L10n.text("Host app is unknown · this helper is not controlled")); continue }
            guard p.customized else {
                let names=app.sourceDevices.compactMap { id in devices.first(where:{$0.id==id})?.name }.sorted()
                statuses[app.id] = .init(names.isEmpty ? L10n.text("Original app playback path") : L10n.text("Original output: %@",ListFormatter.localizedString(byJoining:names)))
                continue
            }
            guard enabled else { statuses[app.id] = .init(L10n.text("Saved · processing is off"), display: .processingOff); continue }
            guard !app.processes.isEmpty else { statuses[app.id] = .init(L10n.text("Saved · waiting for the app to start"), display: .waitingForApp); continue }
            let decision=decideRoute(p,devices:devices,defaultID:defaultID)
            let target:AudioObjectID
            switch decision { case .follow(let id),.explicit(let id):target=id; case .wait:target=0 }
            let output=devices.first(where:{$0.id==target})
            let layout:(Result<[UInt64],Error>)=Result { try output.map(fingerprint) ?? [] }
            let key=AttemptKey(processes:app.processes.sorted(),route:decision,uid:output?.uid,layout:(try? layout.get()) ?? [],active:app.active)
            let sameAttempt = attempts[app.id] == key
            if !sameAttempt { failed.remove(app.id); recoveryCount[app.id]=0 }
            if let notice = statuses[app.id] {
                // Changes to another row or to gain do not restart an unchanged failed attempt.
                statuses[app.id] = retainedFailure(notice, sameAttempt: sameAttempt,
                                                  remainsFailed: failed.contains(app.id), revision: revision,
                                                  selectedOutputUID: p.outputUID)
            }
            attempts[app.id]=key
            guard !failed.contains(app.id), quarantined[app.id] == nil else { continue }
            guard intent.isCurrent(revision) else { continue }
            var failureEvidence: RouteNotice.FailureEvidence = .unspecified
            do {
                let s:TapSession
                if let existing=sessions[app.id] {
                    s=existing
                    let unclassified = Set(s.processes).subtracting(app.processes).intersection(liveObjects ?? [])
                    if p.outputUID != nil, !unclassified.isEmpty {
                        sourceMembershipUnknown = true
                        try s.hold()
                        statuses[app.id] = .init(L10n.text("Process membership is unknown · old source mute requested"))
                        continue
                    }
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
                        statuses[app.id] = .init(L10n.text("Saved · waiting for the app to start"), display: .waitingForApp)
                        continue
                    }
                    failureEvidence = .authorizationUnverified
                    s = try TapSession(processes: app.processes)
                    failureEvidence = .unspecified
                    sessions[app.id] = s
                }
                guard let output else {
                    try s.hold()
                    let rejectedDevice = devices.contains { device in
                        device.hasPhysicalInput && (p.outputUID.map { $0 == device.uid } ?? (device.id == defaultID))
                    }
                    statuses[app.id] = rejectedDevice
                        ? .init(L10n.text("Output unsupported · source mute requested"))
                        : .init(L10n.text("Device unavailable · source mute requested"), display: .missingOutputHeld)
                    continue
                }
                let currentLayout = try layout.get()
                let needsOutputStart = s.outputID != target || s.outputUID != output.uid || appliedLayouts[app.id] != currentLayout
                if !app.active {
                    if idleSince[app.id] == nil { idleSince[app.id] = Date() }
                    // The grace period keeps a current output alive; it never starts a new one.
                    if needsOutputStart || Date().timeIntervalSince(idleSince[app.id]!) >= 2 {
                        try s.hold()
                        statuses[app.id] = .init(L10n.text("Paused · output released, source mute requested"))
                        continue
                    }
                } else { idleSince.removeValue(forKey:app.id) }
                if needsOutputStart {
                    guard quarantined.isEmpty, intent.isCurrent(revision) else {
                        try s.hold()
                        continue
                    }
                    try s.start(output:output)
                    appliedLayouts[app.id]=currentLayout
                    previousFrames[app.id]=(0,Date())
                    guard try intent.finishPreparation(revision, activate: { s.setGain(p.gain) }, discard: { try s.hold() }) else { continue }
                } else {
                    guard intent.commit(revision, { s.setGain(p.gain) }) else { continue }
                }
                let frames=s.renderedFrames
                if let previous=previousFrames[app.id],frames==previous.0,Date().timeIntervalSince(previous.1)>4,app.active {
                    if recoveryCount[app.id,default:0]<1, quarantined.isEmpty, intent.isCurrent(revision) {
                        recoveryCount[app.id,default:0]+=1
                        try s.hold()
                        guard intent.isCurrent(revision) else { continue }
                        try s.start(output:output)
                        guard try intent.finishPreparation(revision, activate: { s.setGain(p.gain) }, discard: { try s.hold() }) else { continue }
                        previousFrames[app.id]=(0,Date()); statuses[app.id] = .init(L10n.text("Recovering audio IO · playback is not verified"), display: .transition); continue
                    }
                    // A global block can prevent recovery from being attempted at all.
                    let attemptedRecovery = recoveryCount[app.id, default: 0] > 0
                    if attemptedRecovery && intent.isCurrent(revision) { failureEvidence = .confirmedRoute }
                    let reason = attemptedRecovery ? L10n.text("No rendered frames for 4 seconds after one recovery attempt")
                        : L10n.text("No rendered frames for 4 seconds")
                    throw HALFailure(operation: reason, code: -20)
                }
                if previousFrames[app.id]?.0 != frames { previousFrames[app.id]=(frames,Date()) }
                if frames>0 {
                    activeRouteIDs.insert(app.id)
                    statuses[app.id] = .init(L10n.text("Rendering to %@ · device playback is not verified",output.name))
                } else { statuses[app.id] = .init(L10n.text("Starting · no output frames observed"), display: .transition) }
            } catch { fail(app.id, error, evidence: failureEvidence) }
        }
    }
    private func recordHoldFailure(_ id: String, _ session: TapSession, _ error: Error) {
        activeRouteIDs.remove(id)
        failed.insert(id)
        if session.cleanupError != nil {
            // Do not call close() here: it also destroys the source-muting tap.
            quarantined[id] = session
            fatalError=L10n.text("Audio cleanup could not be confirmed. Quit AppMixer before starting another route. %@", session.cleanupError?.localizedDescription ?? "")
        }
        statuses[id] = .init(L10n.text("Processing and source mute failed: %@ Original playback may continue.", routeErrorDetail(error)),
                             display: .safetyDetail)
    }

    private func fail(_ id: String, _ error: Error, evidence: RouteNotice.FailureEvidence = .unspecified) {
        let failure = error as? HALFailure
        let displayEvidence = failure?.presentationOperation != nil ? .authorizationUnverified : evidence
        let display = RouteNotice.Display.failure(revision: revision, selectedOutputUID: preferences[id]?.outputUID,
                                                 evidence: displayEvidence)
        let detail = routeErrorDetail(error)
        failed.insert(id)
        activeRouteIDs.remove(id)
        guard let session = sessions[id] else {
            statuses[id] = .init(L10n.text("Not applied: %@ Original playback may continue.", detail),
                                 display: display, safetyEvidence: .originalPlaybackMayContinue)
            return
        }
        if session.cleanupError != nil {
            if retainExplicitTap(enabled: enabled, preference: preferences[id]), !session.sourceMuteRequested { try? session.requestSourceMute() }
            recordHoldFailure(id, session, error)
            return
        }
        if session.sourceMuteRequested || retainExplicitTap(enabled: enabled, preference: preferences[id]) {
            do {
                try session.hold()
                statuses[id] = .init(L10n.text("Processing paused: %@ Source mute requested; restore defaults manually if needed.", detail),
                                     display: display, safetyEvidence: .sourceMuteRequested)
            } catch { recordHoldFailure(id, session, error) }
        } else {
            if intent.isCurrent(revision) { retire(id) }
            else { session.silenceOutput() }
            statuses[id] = .init(L10n.text("Not applied: %@ Original playback may continue.", detail),
                                 display: display, safetyEvidence: .originalPlaybackMayContinue)
        }
    }
    private func routeErrorDetail(_ error: Error) -> String {
        guard let failure = error as? HALFailure else { return error.localizedDescription }
        return L10n.text("%1$@: error %2$d (0x%3$@).", failure.presentationOperation ?? failure.operation,
                         failure.code, String(UInt32(bitPattern: failure.code), radix: 16))
    }

    func shutdown() {
        guard !closed else { return }; closed=true
        for (var address,block) in listeners { AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),&address,notificationQueue,block) }
        listeners.removeAll(); sink=nil
        for id in Array(sessions.keys) { retire(id) }
        for session in quarantined.values { _ = session.close() }
        // A session still uncertain retains its callback memory until process exit.
    }
}
