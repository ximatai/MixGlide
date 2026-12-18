import AppKit
import SwiftUI
import CoreAudio
import Combine

@MainActor final class MixerModel: ObservableObject {
    @Published private(set) var apps: [AudioApp] = []
    @Published private(set) var hasUnidentifiedWebAudio = false
    private(set) var processOutputActivity: ProcessOutputActivity? {
        willSet {
            guard meterPanelVisible else { return }
            if newValue?.refreshesBadges(after: processOutputActivity, at: .now) ?? (processOutputActivity != nil) {
                objectWillChange.send()
            }
        }
    }
    @Published private(set) var devices: [OutputDevice] = []
    @Published private(set) var outputInventoryKnown = false
    @Published private(set) var preferences: [String: Preference] = [:]
    @Published private var routes = RouteObservations()
    @Published private(set) var enabled = false
    @Published private(set) var liveMetersEnabled: Bool
    @Published private(set) var showMeterPermissionGuidance = false
    let meterBands = CurrentValueSubject<[String: [Float]], Never>([:])
    let meterPeaks = CurrentValueSubject<[String: Float], Never>([:])
    private var meterPanelVisible = false
    private var displayedMeterIDs: Set<String> = []
    private var meterTask: Task<Void, Never>?
    private var meterSubscription = MeterSubscription()
    @Published var needsConsent = false
    @Published private(set) var globalError: String?
    @Published private(set) var defaultID: AudioObjectID = 0
    @Published private(set) var softwareOutput: SoftwareOutputState?
    @Published private(set) var holdsAudioResources = false
    private var resourceSequence: UInt64 = 0
    private let intent = RouteRevision()
    private let currentDefault: @Sendable () -> AudioObjectID
    private let controller: AudioController
    private var pendingWork = PendingRouteWork()
    private var draining = false
    @Published private var revision: UInt64 = 0
    private var appliedSequence:UInt64=0
    private var activityFeed = ProcessOutputActivityFeed(startedAt: .now)
    @Published private var appliedRevision: UInt64?
    // nil means a global change is pending. Otherwise accumulate every row edited
    // since the last accepted snapshot, including coalesced wheel/drag updates.
    private var pendingRowEdits: Set<AudioApp.ID>?
    @Published private var controllerSleeping = false
    @Published private var hasUnverifiedAudioStart = false
    private var controllerRouteUncertain = true
    private var closed=false
    private var timer:Timer?
    private var observers:[NSObjectProtocol]=[]
    private let preferenceWriter: MixerPreferenceWriter
    @Published private(set) var showIntroduction = false
    @Published private(set) var softwareVolumes: [String: SoftwareVolumePreference] = [:]
    @Published private var memory = DeviceVolumeMemory()
    private let store: MixerPreferencesStore
    @Published var appearance: MixerAppearance {
        didSet {
            if appearance != oldValue { store.appearance = appearance }
            if appearance.showSystemAudioProcesses != oldValue.showSystemAudioProcesses { refreshVisibleApps() }
        }
    }
    @Published private(set) var volumeScenes: [VolumeScene] = []
    @Published private(set) var sceneChangePending = false
    private var policy = AudioManagementPolicy()
    @Published private(set) var ignoredApps: [String: String] = [:]
    private var pinnedOrder = PinnedOrder()
    private var manualOrder = ManualAppOrder()
    @Published private(set) var hasManualOrder = false
    @Published private var pinned: [String: PinnedApplication] = [:]
    private var discoveredApps: [AudioApp] = []
    private var consent: MixGlideConsent = .notAsked
    private var visibility = PanelAppVisibility()
    private var discoveryKnown = false
    @Published private var audioChangeHistory = AudioChangeHistory()
    init(store: MixerPreferencesStore = MixerPreferencesStore(), backend: (any AudioRouteBackend)? = nil,
         makeController: (RouteRevision, any AudioRouteBackend) -> AudioController = {
             AudioController(intent: $0, backend: $1)
         }) {
        let routeBackend = backend ?? CoreAudioRouteBackend()
        currentDefault = { routeBackend.defaultOutput() }
        controller = makeController(intent, routeBackend)
        let monitorHardware = backend == nil
        self.store = store
        preferenceWriter = MixerPreferenceWriter(store: store)
        appearance = store.appearance
        liveMetersEnabled = store.liveMetersEnabled
        memory = store.deviceVolumes()
        softwareVolumes = store.softwareVolumes
        showIntroduction = store.showIntroduction
        ignoredApps = store.ignoredApps
        policy.ignored = Set(ignoredApps.keys)
        preferences = store.routes()
        volumeScenes = store.scenes()
        let favorites = store.loadPins()
        pinned = favorites.pins
        pinnedOrder = favorites.order
        manualOrder = store.manualOrder
        enabled = store.enabled
        if enabled { consent = .enabled }
        refreshVisibleApps()
        let center=NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName:NSWorkspace.willSleepNotification,object:nil,queue:.main) { [weak self] _ in
            Task { @MainActor in await self?.updateSleepState(true) }
        })
        observers.append(center.addObserver(forName:NSWorkspace.didWakeNotification,object:nil,queue:.main) { [weak self] _ in
            Task { @MainActor in await self?.updateSleepState(false) }
        })
        Task { [weak self] in
            guard let self else { return }
            await controller.start(monitorHardware: monitorHardware) { [weak self] snapshot in self?.apply(snapshot) }
            self.request(scan:true)
        }
        updateScanCadence()
    }

    private var scenesVisible = false
    func setScenesVisible(_ visible: Bool) {
        guard !closed, visible != scenesVisible else { return }
        scenesVisible = visible
        updateScanCadence()
        if visible { request(scan: true) }
    }

    private func updateScanCadence() {
        guard !closed else { return }
        if activityFeed.sleeping {
            timer?.invalidate()
            timer = nil
            return
        }
        let cadence = ScanCadence.select(visible: meterPanelVisible || scenesVisible,
                                         processing: enabled, hasCustomRoutes: !preferences.isEmpty,
                                         softwareOutput: softwareOutput?.needsMonitoring == true,
                                         settled: appliedRevision == revision && !controllerRouteUncertain)
        guard timer?.timeInterval != cadence.rawValue else { return }
        timer?.invalidate()
        let next = Timer.scheduledTimer(withTimeInterval: cadence.rawValue, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.request(scan: true) }
        }
        if cadence == .idle { next.tolerance = 0.5 }
        timer = next
    }

    func openApplication(_ id: AudioApp.ID) async -> Bool {
        guard !closed, let app = apps.first(where: { $0.id == id }) else { return false }
        return await MixerAppLauncher.open(app, pinned: isPinned(app))
    }

    func preference(_ app: AudioApp) -> Preference {
        preferences[app.id] ?? Preference(name: app.name, appPath: isPinned(app) ? nil : app.url?.path)
    }
    // Only an unchanged, non-rendering row's informational text may bridge a
    // pending edit. Never promote an old route failure or playback confirmation.
    private func detailRevision(for app: AudioApp) -> UInt64 {
        guard let appliedRevision, revision != appliedRevision,
              pendingRowEdits?.contains(app.id) == false,
              !routes.rendering.contains(app.id),
              let notice = routes.notices[app.id], notice.display == .detail,
              notice.safetyEvidence == nil else { return revision }
        return appliedRevision
    }

    func routeNotice(for app: AudioApp) -> RouteNotice? {
        currentRouteNotice(routes.notices[app.id], revision: detailRevision(for: app), appliedRevision: appliedRevision)
    }

    func isSelectedOutputUnavailable(for app: AudioApp) -> Bool {
        let uid = preference(app).outputUID
        return confirmedOutputUnavailable(uid: uid, inventoryKnown: outputInventoryKnown
                                          && appliedRevision == revision && !controllerSleeping,
                                          containsUID: devices.contains { $0.uid == uid })
    }

    var permissionNotice: MixerPermissionNotice? {
        let currentStartIssue = enabled && appliedRevision == revision && hasUnverifiedAudioStart
        return classifyMixerPermissionNotice(appDeclined: consent == .declined,
                                             systemUnverified: currentStartIssue,
                                             globalError: globalError != nil, presentingConsent: needsConsent)
    }

    func rowIssue(for app: AudioApp) -> MixerRowIssue? {
        guard !closed else { return nil }
        return routes.issue(for: app.id, revision: detailRevision(for: app), appliedRevision: appliedRevision,
                            enabled: enabled, controllable: app.controllable, customized: preference(app).customized,
                            unavailable: isSelectedOutputUnavailable(for: app),
                            blocked: controllerSleeping || needsConsent || globalError != nil || permissionNotice != nil)
    }

    func rowState(for app: AudioApp, issue: MixerRowIssue?) -> MixerRowState {
        let pref = preference(app)
        guard app.controllable else { return .attention }
        if enabled && pref.customized && undoInventoryIsKnown && eligibleDevice(for: pref) == nil {
            if case .outputUnavailable = issue { return .unavailable }
            return .attention
        }
        return .resolve(issue: issue, customized: pref.customized, enabled: enabled,
                        current: appliedRevision == revision, blocked: controllerSleeping || globalError != nil ||
                            (permissionNotice != nil && !routes.rendering.contains(app.id)),
                        rendering: routes.rendering.contains(app.id), muted: pref.muted,
                        online: !app.processes.isEmpty && (app.active || routes.rendering.contains(app.id)),
                        zeroVolume: pref.volume == 0, safetyEvidence: routeNotice(for: app)?.safetyEvidence)
    }

    var canRetryCurrentRowIssue: Bool {
        enabled && !closed && !controllerSleeping && !sceneChangePending
            && appliedRevision == revision && globalError == nil && permissionNotice == nil && !needsConsent
    }

    func beginVolumeGesture(for app: AudioApp) -> UUID? {
        guard !closed, !sceneChangePending, canManage(app) else { return nil }
        let current = preference(app)
        return audioChangeHistory.beginVolumeGesture(for: app, volume: current.volume,
                                                     destination: undoDestination(for: current))
    }

    func endVolumeGesture(_ gesture: UUID) {
        var history = audioChangeHistory
        history.endVolumeGesture(gesture)
        if history != audioChangeHistory { audioChangeHistory = history }
    }

    func setVolume(for app: AudioApp, to value: Double, gesture: UUID? = nil) {
        guard !closed, !sceneChangePending, canManage(app), value.isFinite, (0...100).contains(value) else { return }
        let current = preference(app)
        var history = audioChangeHistory
        guard history.recordVolume(for: app, before: current.volume, after: value,
                                   destination: undoDestination(for: current), gesture: gesture) else { return }
        audioChangeHistory = history
        edit(app, promptForConsent: true, preserveAudioHistory: true) { $0.volume = value }
    }

    func toggleMute(for app: AudioApp) {
        guard !closed, !sceneChangePending, canManage(app) else { return }
        let current = preference(app)
        audioChangeHistory.recordMute(for: app, before: current.muted, destination: undoDestination(for: current))
        edit(app, promptForConsent: true, preserveAudioHistory: true) { $0.muted.toggle() }
    }

    var isSceneUndoPending: Bool {
        if case .scene = audioChangeHistory.step { return true }
        return false
    }

    var canUndoAudioChange: Bool {
        guard !sceneChangePending else { return false }
        if case let .scene(scene) = audioChangeHistory.step { return sceneUndoCandidate(scene) != nil }
        return audioUndoCandidate() != nil
    }

    func undoAudioChange(onSceneRejected: @escaping @MainActor () -> Void = {}) {
        guard !sceneChangePending else { return }
        if case let .scene(scene) = audioChangeHistory.step {
            Task {
                guard !closed, !sceneChangePending else { return }
                guard audioChangeHistory.step == .scene(scene) else { onSceneRejected(); return }
                if !(await undoScene(scene)), !closed { onSceneRejected() }
            }
            return
        }
        guard let (app, restored, change) = audioUndoCandidate() else { return }
        audioChangeHistory.clear()
        edit(app, promptForConsent: false, preserveAudioHistory: true) {
            switch change {
            case .volume: $0.volume = restored.volume
            case .mute: $0.muted = restored.muted
            }
        }
    }

    private var undoInventoryIsKnown: Bool {
        outputInventoryKnown && !controllerSleeping && globalError == nil
    }

    private func undoDestination(for preference: Preference) -> AudioUndoDestination {
        // Record the last verified device even if a prior gain edit is still pending.
        // Performing a gain increase is stricter and requires the current revision.
        AudioUndoDestination(preference: preference, inventoryIsCurrent: undoInventoryIsKnown,
                             devices: devices, defaultID: defaultID)
    }

    private func audioUndoCandidate() -> (AudioApp, Preference, AudioUndoEntry.Change)? {
        guard !closed, !needsConsent, let entry = audioChangeHistory.entry, !policy.excludes(entry.appID) else { return nil }
        let sourceOnline = discoveredApps.contains { $0.id == entry.appID && !$0.processes.isEmpty }
        // Only use saved identity here. Undo must not promote a display name or path
        // from an old row into the routing preferences.
        let app = AudioApp(id: entry.appID, name: preferences[entry.appID]?.name ?? entry.appName,
                           url: nil, processes: [], active: false, sourceDevices: [])
        let current = preference(app)
        let output = undoOutputContext(for: current, sourceOnline: sourceOnline)
        guard let restored = entry.restoredPreference(current, output: output) else { return nil }
        return (app, restored, entry.change)
    }

    private func undoOutputContext(for preference: Preference, sourceOnline: Bool) -> AudioUndoOutputContext {
        AudioUndoOutputContext(preference: preference, inventoryIsKnown: undoInventoryIsKnown,
                               inventoryIsCurrent: appliedRevision == revision,
                               devices: devices, defaultID: defaultID, processingEnabled: enabled,
                               sourceOnline: sourceOnline)
    }

    var sceneAppList: SceneAppList {
        let primary = Set(apps.map(\.id)).union(preferences.keys).union(memory.entries.keys)
        return SceneAppList(candidates: sceneCandidates, primaryIDs: primary)
    }

    var sceneCandidates: [VolumeSceneApp] {
        var seen: Set<String> = []
        return (apps + discoveredApps).compactMap { app in
            guard canManage(app), seen.insert(app.id).inserted else { return nil }
            let current = preference(app)
            return VolumeSceneApp(id: app.id, name: app.name, volume: current.volume, muted: current.muted)
        }
    }

    func saveVolumeScene(name: String, appIDs: Set<String>) -> Bool {
        guard !closed, !sceneChangePending, let scene = VolumeScene.create(name: name, appIDs: appIDs,
                                                     candidates: sceneCandidates, existing: volumeScenes)
        else { return false }
        volumeScenes.append(scene)
        store.saveScenes(volumeScenes)
        return true
    }

    func deleteVolumeScene(_ id: UUID) {
        guard !closed, !sceneChangePending, let index = volumeScenes.firstIndex(where: { $0.id == id }) else { return }
        volumeScenes.remove(at: index)
        store.saveScenes(volumeScenes)
    }

    func previewVolumeScene(_ id: UUID) -> VolumeScenePreview? {
        guard !closed, let scene = volumeScenes.first(where: { $0.id == id }) else { return nil }
        return makeVolumeScenePreview(scene, sources: sceneSources(for: Set(scene.apps.map(\.id))))
    }

    func applyVolumeScene(_ preview: VolumeScenePreview) async -> VolumeSceneApplyResult {
        guard !closed, !sceneChangePending else { return .unavailable }
        guard let current = previewVolumeScene(preview.sceneID), current == preview else { return .stale }
        guard sceneRoutingIsCurrent, !current.changes.isEmpty else { return .unavailable }

        guard let updates = current.replacements(in: preferences) else { return .stale }
        guard await commitScenePreferences(updates, routes: current.routes, restoring: false) else { return .stale }
        audioChangeHistory.recordScene(VolumeSceneUndo(current))
        return .applied
    }

    private var sceneTopologyIsCurrent: Bool {
        !closed && !sceneChangePending && appliedRevision == revision && undoInventoryIsKnown && !needsConsent
    }

    private var sceneRoutingIsCurrent: Bool { enabled && sceneTopologyIsCurrent }

    private func sceneSources(for ids: Set<String>, requireRendering: Bool = true) -> [String: VolumeSceneSource] {
        var sources: [String: VolumeSceneSource] = [:]
        let canVerify = sceneTopologyIsCurrent && (!requireRendering || enabled)
        for app in discoveredApps where ids.contains(app.id) && !policy.excludes(app.id) {
            let rendered = app.active && routes.rendering.contains(app.id)
            sources[app.id] = .observed(app, preference: preference(app),
                                        canVerify: canVerify && (!requireRendering || rendered),
                                        devices: devices, defaultID: defaultID)
        }
        for id in ids where sources[id] == nil {
            let saved = preferences[id] ?? Preference(name: id)
            let offline = AudioApp(id: id, name: saved.name, url: nil, processes: [], active: false, sourceDevices: [])
            sources[id] = VolumeSceneSource(app: offline, preference: saved, route: nil)
        }
        return sources
    }

    private func sceneUndoCandidate(_ scene: VolumeSceneUndo) -> [String: Preference]? {
        guard sceneTopologyIsCurrent else { return nil }
        // While paused, undo only saves preferences and need not have an active renderer.
        let sources = sceneSources(for: Set(scene.changes.map(\.id)), requireRendering: enabled)
        return scene.restoringPreferences(from: sources) { current in
            undoOutputContext(for: current, sourceOnline: true)
        }
    }

    private func undoScene(_ scene: VolumeSceneUndo) async -> Bool {
        guard let restored = sceneUndoCandidate(scene),
              await commitScenePreferences(restored, routes: scene.routes, restoring: true) else { return false }
        audioChangeHistory.clear()
        return true
    }

    private func commitScenePreferences(
        _ replacements: [String: Preference], routes: [String: VolumeSceneRoute], restoring: Bool
    ) async -> Bool {
        guard !sceneChangePending else { return false }
        let expected = preferences.filter { replacements[$0.key] != nil }
        let priorRevision = revision
        sceneChangePending = true
        pendingRowEdits = nil
        revision = intent.advance()
        let nextRevision = revision
        let accepted = await controller.commitVolumeScene(
            replacements, expected: expected, routes: routes, expectedRevision: priorRevision,
            revision: nextRevision, processing: enabled, restoring: restoring
        )
        sceneChangePending = false
        guard !closed else { return false }
        if accepted {
            // The audio owner accepted the whole batch. No local preferences are changed on rejection.
            preferences.merge(replacements) { _, replacement in replacement }
            preferenceWriter.schedule(routes: preferences)
        } else {
            // Reconcile the unchanged preferences with the new revision after a rejected attempt.
            request(scan: true)
        }
        return accepted
    }

    func edit(_ app: AudioApp, promptForConsent: Bool = true, _ change: (inout Preference) -> Void) {
        edit(app, promptForConsent: promptForConsent, preserveAudioHistory: false, change)
    }

    private func edit(_ app: AudioApp, promptForConsent: Bool, preserveAudioHistory: Bool,
                      _ change: (inout Preference) -> Void) {
        guard !closed, !sceneChangePending, canManage(app) else { return }
        let previous = preference(app)
        var p = previous
        change(&p)
        p.name = app.name
        if !isPinned(app) { p.appPath = app.url?.path ?? p.appPath }
        applyPreference(p, replacing: previous, id: app.id, preserveAudioHistory: preserveAudioHistory,
                        promptForConsent: promptForConsent && !app.processes.isEmpty)
    }

    private func applyPreference(_ p: Preference, replacing previous: Preference, id: String,
                                 preserveAudioHistory: Bool, promptForConsent: Bool) {
        guard p != previous else { return }
        if !preserveAudioHistory {
            var history = audioChangeHistory
            history.invalidateEdit(for: id, before: previous, after: p)
            if history != audioChangeHistory { audioChangeHistory = history }
        }
        let target = memory.recordingTarget(appID: id, before: previous, after: p,
                                            confirmedUID: memoryUID(for: p))
        if let target { memory.record(p.volume, appID: id, uid: target) }
        if p.customized { preferences[id]=p } else { preferences.removeValue(forKey:id) }
        if previous.outputUID != p.outputUID {
            routes.switchingOutput(for: id)
        }
        preferenceWriter.schedule(routes: preferences, changedMemory: target == nil ? nil : memory)
        if promptForConsent && p.customized && !enabled && consent == .notAsked && showIntroduction { needsConsent=true }
        request(scan: false, editedAppID: id)
    }
    func reset(_ app: AudioApp) {
        guard !closed, !sceneChangePending, canManage(app) else { return }
        if memory.enabled(app.id) { toggleMemory(for: app) }
        edit(app) { $0.volume = 100; $0.muted = false; $0.outputUID = nil; $0.outputName = nil }
    }

    private func eligibleDevice(for pref: Preference) -> OutputDevice? {
        guard undoInventoryIsKnown else { return nil }
        return devices.first { device in
            device.profile.allowsRouting && (pref.outputUID.map { $0 == device.uid } ?? (device.id == defaultID))
        }
    }

    // Only sample the live default on opt-in writes, never while rendering rows.
    private func memoryUID(for pref: Preference) -> String? {
        guard let device = eligibleDevice(for: pref),
              pref.outputUID != nil || device.id == currentDefault() else { return nil }
        return device.uid
    }

    func remembersVolume(for app: AudioApp) -> Bool { memory.enabled(app.id) }

    func toggleMemory(for app: AudioApp) {
        guard !closed, !sceneChangePending, canManage(app) else { return }
        let pref = preference(app)
        memory.setEnabled(!memory.enabled(app.id), appID: app.id)
        if memory.enabled(app.id), appliedRevision == revision {
            memory.record(pref.volume, appID: app.id, uid: memoryUID(for: pref))
        }
        preferenceWriter.saveMemoryNow(memory)
    }

    func rememberedVolume(for app: AudioApp, on device: OutputDevice) -> Double? {
        guard device.profile.allowsRouting else { return nil }
        return memory.volume(app.id, uid: device.uid)
    }

    func selectOutput(_ device: OutputDevice?, for app: AudioApp) {
        guard let device else {
            edit(app) { $0.outputUID = nil; $0.outputName = nil }
            return
        }
        guard undoInventoryIsKnown, device.profile.allowsRouting, devices.contains(device) else { return }
        let pref = preference(app)
        guard pref.outputUID != device.uid else { return }
        let volume = memory.selectionVolume(app.id, uid: device.uid, current: pref.volume)
        edit(app) { $0.outputUID = device.uid; $0.outputName = device.name; $0.volume = volume }
    }

    func recallOption(for app: AudioApp) -> (device: OutputDevice, volume: Double)? {
        let pref = preference(app)
        guard appliedRevision == revision, !sceneChangePending, !needsConsent,
              let device = eligibleDevice(for: pref),
              let value = rememberedVolume(for: app, on: device), value != pref.volume else { return nil }
        return (device, value)
    }

    func recall(_ device: OutputDevice, volume: Double, for app: AudioApp) {
        guard let option = recallOption(for: app), option.device == device, option.volume == volume else { return }
        // Pin an explicitly recalled volume to the named device, even if the system changes mid-action.
        if preference(app).outputUID == device.uid {
            setVolume(for: app, to: volume)
        } else {
            edit(app) { $0.outputUID = device.uid; $0.outputName = device.name; $0.volume = volume }
        }
    }
    private func canManage(_ app: AudioApp) -> Bool {
        app.controllable && !policy.excludes(app.id)
    }

    func ignore(_ app: AudioApp) {
        guard !closed, !sceneChangePending, app.controllable, apps.contains(where: { $0.id == app.id }) else { return }
        ignoredApps[app.id] = app.name
        exclusionsChanged()
    }

    func restoreIgnoredApp(_ id: String) {
        guard !closed, !sceneChangePending, ignoredApps.removeValue(forKey: id) != nil else { return }
        exclusionsChanged()
    }

    private func exclusionsChanged() {
        store.ignoredApps = ignoredApps
        policy.ignored = Set(ignoredApps.keys)
        if let entry = audioChangeHistory.entry, policy.excludes(entry.appID) {
            audioChangeHistory.clear()
        } else if case let .scene(scene) = audioChangeHistory.step,
                  scene.changes.contains(where: { policy.excludes($0.id) }) {
            audioChangeHistory.clear()
        }
        refreshVisibleApps()
        request(scan: false) // Advance intent immediately. The controller rescans on policy changes.
    }

    var managedApps: [ManagedApp] {
        let ids = Set(pinned.keys).union(ignoredApps.keys).union(memory.entries.keys)
            .union(preferences.compactMap { $0.value.outputUID == nil ? nil : $0.key })
        let names = Dictionary(discoveredApps.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        return ManagedApp.sorted(ids.map { id in
            let pref = preferences[id]
            let name = names[id] ?? ignoredApps[id] ?? pinned[id]?.name ?? pref?.name ?? id
            let device = pref?.outputUID.flatMap { uid in devices.first { $0.uid == uid } }
            return ManagedApp(id: id, name: name.isEmpty ? id : name, ignored: ignoredApps[id] != nil,
                              pinned: pinned[id] != nil, remembersVolume: memory.enabled(id),
                              outputUID: pref?.outputUID, outputName: device?.menuName(in: devices) ?? pref?.outputName)
        })
    }

    func unpinSavedApp(_ id: String) {
        guard !closed, !sceneChangePending, pinned.removeValue(forKey: id) != nil else { return }
        persistPins()
    }

    func forgetSavedVolumes(_ id: String) {
        guard !closed, !sceneChangePending, memory.enabled(id) else { return }
        memory.setEnabled(false, appID: id)
        preferenceWriter.saveMemoryNow(memory)
    }

    func followSystemForSavedApp(_ id: String, replacing uid: String) {
        guard !closed, !sceneChangePending, let previous = preferences[id],
              previous.outputUID == uid else { return }
        var next = previous
        next.outputUID = nil
        next.outputName = nil
        // Only edit the stored selection. Ignored and protected apps stay excluded.
        applyPreference(next, replacing: previous, id: id, preserveAudioHistory: false, promptForConsent: false)
    }

    func isOfflineFavorite(_ app: AudioApp) -> Bool { visibility.offlineFavorites.contains(app.id) }

    func isPinned(_ app: AudioApp) -> Bool { pinned[app.id] != nil }

    func togglePinned(_ app: AudioApp) {
        guard !closed, app.controllable, apps.contains(where: { $0.id == app.id }) else { return }
        if isPinned(app) { pinned.removeValue(forKey: app.id) }
        else { pinned[app.id] = PinnedApplication(app) }
        persistPins()
    }

    func moveApp(_ id: String, relativeTo anchor: String, after: Bool, snapshot: [AudioApp]) {
        guard !closed, !sceneChangePending, !needsConsent,
              manualOrder.move(id, relativeTo: anchor, after: after, rows: apps, pins: pinnedOrder, snapshot: snapshot) else { return }
        store.manualOrder = manualOrder
        refreshVisibleApps()
    }

    func resetAppOrder() {
        guard !closed, hasManualOrder else { return }
        manualOrder = ManualAppOrder()
        store.manualOrder = manualOrder
        refreshVisibleApps()
    }

    private func persistPins() {
        pinnedOrder = PinnedOrder(saved: pinnedOrder.ids, pins: pinned)
        store.savePins(pinned)
        store.saveOrder(pinnedOrder)
        refreshVisibleApps()
    }

    func resetVolume(_ app: AudioApp) { edit(app, promptForConsent: false) { $0.resetVolume() } }

    func dismissIntroduction() {
        showIntroduction = false
        store.dismissIntroduction()
    }

    func deferConsent() {
        consent = .declined
        needsConsent = false
        dismissIntroduction()
    }

    func toggleLiveMeters() {
        guard !closed else { return }
        liveMetersEnabled.toggle()
        store.liveMetersEnabled = liveMetersEnabled
        updateMeterSubscription()
    }

    func setMeterPanelVisible(_ visible: Bool) {
        guard !closed, meterPanelVisible != visible else { return }
        meterPanelVisible = visible
        updateScanCadence()
        if visible { request(scan: true) }
        updateMeterSubscription()
    }

    private var spectrumDemand: Set<String> {
        appearance.layout == .capsule ? displayedMeterIDs : []
    }

    private func updateMeterSubscription() {
        guard meterSubscription.update(enabled: liveMetersEnabled, visible: meterPanelVisible) else { return }
        let generation = meterSubscription.generation
        let requested = meterSubscription.requested
        let controller = controller
        meterTask?.cancel()
        if !meterBands.value.isEmpty { meterBands.send([:]) }
        if !meterPeaks.value.isEmpty { meterPeaks.send([:]) }
        if showMeterPermissionGuidance { showMeterPermissionGuidance = false }
        meterTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await controller.setMetersRequested(requested, generation: generation)
            guard requested else { return }
            let analyzer = SpectrumAnalyzer()
            while !Task.isCancelled {
                guard let spectrumIDs = self?.spectrumDemand else { return }
                let deadline = ContinuousClock.now.advanced(by: .milliseconds(spectrumIDs.isEmpty ? 65 : 33))
                let readout = await controller.meterReadout(generation: generation, spectrumIDs: spectrumIDs)
                guard !Task.isCancelled, let self else { return }
                let bands = readout.windows.isEmpty ? [:] : await analyzer.analyze(readout.windows)
                guard !Task.isCancelled else { return }
                if self.spectrumDemand == spectrumIDs && self.meterBands.value != bands {
                    self.meterBands.send(bands)
                }
                if self.meterPeaks.value != readout.peaks { self.meterPeaks.send(readout.peaks) }
                if self.showMeterPermissionGuidance != readout.showPermissionGuidance {
                    self.showMeterPermissionGuidance = readout.showPermissionGuidance
                }
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            }
        }
    }

    func toggleEnabled() {
        guard !closed, !sceneChangePending else { return }
        enabled.toggle()
        if enabled { consent = .enabled; dismissIntroduction() }
        updateScanCadence()
        store.enabled = enabled
        request(scan: true)
    }

    func enableSoftwareOutput(uid: String) {
        guard !closed else { return }
        let preference = softwareVolumes[uid]
        Task { await controller.enableSoftwareOutput(uid: uid, preference: preference) }
    }

    func disableSoftwareOutput(token: SystemOutputToken) {
        guard !closed else { return }
        Task { await controller.disableSoftwareOutput(token: token) }
    }

    private var pendingSoftwareVolume: (value: Double, token: SystemOutputToken)?
    private var sendingSoftwareVolume = false

    func changeSoftwareOutput(_ change: SystemOutputChange, token: SystemOutputToken) {
        guard !closed else { return }
        guard case .volume(let value) = change else {
            Task { await controller.changeSoftwareOutput(change, token: token) }
            return
        }
        // While the audio actor is busy, only the newest slider position matters.
        pendingSoftwareVolume = (value, token)
        guard !sendingSoftwareVolume else { return }
        sendingSoftwareVolume = true
        Task {
            defer { sendingSoftwareVolume = false }
            while !closed, let next = pendingSoftwareVolume {
                pendingSoftwareVolume = nil
                await controller.changeSoftwareOutput(.volume(next.value), token: next.token)
            }
        }
    }

    func copyDiagnostics() async -> Bool {
        let info = Bundle.main.infoDictionary
        let explicit = preferences.filter { !policy.excludes($0.key) && $0.value.outputUID != nil }.values
        let waiting = explicit.filter { decideRoute($0, devices: devices, defaultID: defaultID) == .wait }
        let selected = Set(explicit.compactMap(\.outputUID))
        let defaultOutput = defaultID
        let outputs = devices.filter { $0.id == defaultOutput || selected.contains($0.uid) }
        var diagnostic = LocalDiagnostics(
            version: info?["CFBundleShortVersionString"] as? String ?? "unknown",
            build: info?["CFBundleVersion"] as? String ?? "unknown",
            mixGlideConsent: consent,
            processingEnabled: enabled,
            visibleOutputCount: devices.count,
            renderingRouteCount: routes.rendering.count,
            explicitRouteCount: explicit.count,
            waitingExplicitRouteCount: waiting.count,
            routeStateUncertain: diagnosticRouteIsUncertain(currentRevision: revision, appliedRevision: appliedRevision,
                                                           controllerUncertain: controllerRouteUncertain)
        )
        diagnostic.failures = apps.compactMap { routeNotice(for: $0)?.failure }
        let clipboard = NSPasteboard.general.changeCount
        let generation = appliedSequence
        diagnostic.outputs = await Task.detached(priority: .utility) {
            outputs.compactMap { OutputDiagnostics.read($0, defaultID: defaultOutput) }
        }.value
        if diagnostic.outputs.count != outputs.count || appliedSequence != generation {
            diagnostic.routeStateUncertain = true
        }
        guard !closed, !Task.isCancelled, clipboard == NSPasteboard.general.changeCount,
              let text = diagnostic.clipboardText() else { return false }
        NSPasteboard.general.prepareForNewContents(with: .currentHostOnly)
        return NSPasteboard.general.setString(text, forType: .string)
    }

    private func refreshVisibleApps() {
        // A failed scan is not evidence of exit. Retain the last display
        // identities without passing stale processes back to the audio owner.
        let previousOffline = visibility.offlineFavorites
        let isRunning: (String) -> Bool = { id in
            NSRunningApplication.runningApplications(withBundleIdentifier: id).contains { !$0.isTerminated }
        }
        let visible: [AudioApp]
        if discoveryKnown {
            visible = visibility.rows(discoveredApps, pinned: pinned, policy: policy, now: .now,
                                      showSystemProcesses: appearance.showSystemAudioProcesses,
                                      configured: { self.preferences[$0]?.customized == true || self.memory.enabled($0) },
                                      needsAttention: { app in
                switch self.rowIssue(for: app) {
                case .safetyWarning, .routingFailed: return true
                default: return false
                }
            }, isRunning: isRunning)
        } else {
            visible = visibility.retainedRows(apps, pinned: pinned, policy: policy, isRunning: isRunning)
        }
        let unidentified = discoveryKnown && !controllerSleeping && visibility.hasUnidentifiedWebAudio
        if unidentified != hasUnidentifiedWebAudio { hasUnidentifiedWebAudio = unidentified }
        let previousOrder = manualOrder
        let rows = manualOrder.arrange(visible, pins: pinnedOrder, previous: apps)
        if manualOrder != previousOrder { store.manualOrder = manualOrder }
        let custom = !manualOrder.isEmpty
        if hasManualOrder != custom { hasManualOrder = custom }
        if apps != rows {
            displayedMeterIDs = Set(rows.lazy.filter { $0.controllable && !$0.processes.isEmpty }.map(\.id))
            apps = rows
        } else if previousOffline != visibility.offlineFavorites {
            // A favorite can launch or quit without ever creating an audio stream.
            objectWillChange.send()
        }
    }
    func retryAll() {
        guard !sceneChangePending else { return }
        request(scan: true, retry: .all)
    }

    func retry(appID: String) {
        guard canRetryCurrentRowIssue, let app = apps.first(where: { $0.id == appID }),
              app.controllable, let issue = rowIssue(for: app) else { return }
        switch issue {
        case .routingFailed, .safetyWarning: request(scan: true, retry: .apps([appID]))
        case .outputUnavailable, .status: break
        }
    }
    private func request(scan: Bool, retry: RouteRetry = .none, editedAppID: AudioApp.ID? = nil) {
        guard !closed else { return }
        pendingWork.enqueue(scan: scan, retry: retry)
        guard !sceneChangePending else { return }
        // A routine scan must not supersede a route currently being prepared.
        if !scan || retry != .none || revision == 0 {
            if let editedAppID, retry == .none {
                pendingRowEdits?.insert(editedAppID)
            } else {
                pendingRowEdits = nil
            }
            revision = intent.advance()
        }
        guard !draining else { return }
        draining = true
        Task { [weak self] in await self?.drainRequests() }
    }

    private func drainRequests() async {
        defer { draining = false }
        while !closed, !sceneChangePending, let work = pendingWork.take() {
            await controller.update(preferences: preferences, enabled: enabled,
                                    revision: revision, scan: work.scan, retry: work.retry, ignored: policy.ignored)
        }
    }
    private func updateSleepState(_ sleeping: Bool) async {
        guard !closed else { return }
        activityFeed.setSleeping(sleeping, at: .now)
        updateScanCadence()
        if processOutputActivity != nil { processOutputActivity = nil }
        await controller.setSleeping(sleeping)
    }

    private func apply(_ snapshot:AudioSnapshot) {
        guard !closed else { return }
        defer { updateScanCadence() }
        if snapshot.sequence > resourceSequence {
            resourceSequence = snapshot.sequence
            if holdsAudioResources != snapshot.holdsAudioResources { holdsAudioResources = snapshot.holdsAudioResources }
            if softwareOutput != snapshot.softwareOutput {
                // Interruptions publish an unavailable state. Only an explicit
                // stop clears the resume hint. An unsuccessful check saves nothing.
                if let next = snapshot.softwareOutput, let saved = SoftwareVolumePreference(next) {
                    softwareVolumes[next.uid] = saved
                    store.softwareVolumes = softwareVolumes
                } else if snapshot.softwareOutput == nil, let previous = softwareOutput,
                          softwareVolumes[previous.uid] != nil {
                    softwareVolumes[previous.uid]?.resume = false
                    store.softwareVolumes = softwareVolumes
                }
                softwareOutput = snapshot.softwareOutput
            }
        }
        // The process scan is independent of the routing revision. Sequence still
        // prevents an older scan from overwriting a newer observation or failure.
        activityFeed.accept(snapshot.processOutputActivity, sequence: snapshot.sequence)
        if processOutputActivity != activityFeed.latest { processOutputActivity = activityFeed.latest }
        guard snapshot.revision==revision,snapshot.sequence>appliedSequence else { return }
        appliedSequence=snapshot.sequence
        pendingRowEdits = []
        if appliedRevision != snapshot.revision { appliedRevision = snapshot.revision }
        if controllerSleeping != snapshot.sleeping { controllerSleeping = snapshot.sleeping }
        if hasUnverifiedAudioStart != snapshot.hasUnverifiedAudioStart { hasUnverifiedAudioStart = snapshot.hasUnverifiedAudioStart }
        controllerRouteUncertain = snapshot.routeStateUncertain
        if routes != snapshot.routes { routes = snapshot.routes }
        // Idle candidates can change without a published mixer row changing.
        if scenesVisible && (discoveredApps != snapshot.apps || policy != snapshot.policy) {
            objectWillChange.send()
        }
        policy = snapshot.policy
        discoveryKnown = snapshot.discoveryKnown
        discoveredApps = snapshot.apps
        if devices != snapshot.devices { devices=snapshot.devices }
        if outputInventoryKnown != snapshot.outputInventoryKnown { outputInventoryKnown = snapshot.outputInventoryKnown }
        if defaultID != snapshot.defaultID { defaultID=snapshot.defaultID }
        if globalError != snapshot.error { globalError=snapshot.error }
        refreshVisibleApps()
    }
    func shutdown() async {
        guard !closed else { return }; closed=true
        meterTask?.cancel()
        meterBands.send([:])
        meterPeaks.send([:])
        _ = intent.advance()
        timer?.invalidate(); timer=nil
        preferenceWriter.flush()
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }; observers.removeAll()
        await controller.shutdown()
    }
}
