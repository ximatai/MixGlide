import AppKit
import SwiftUI
import CoreAudio
import UniformTypeIdentifiers

@MainActor final class MixerModel: ObservableObject {
    @Published private(set) var apps: [AudioApp] = []
    @Published private(set) var devices: [OutputDevice] = []
    @Published private(set) var outputInventoryKnown = false
    @Published private(set) var preferences: [String: Preference] = [:]
    @Published private(set) var activeRouteIDs:Set<String>=[]
    @Published private(set) var statuses: [String: RouteNotice] = [:]
    @Published private(set) var enabled = false
    @Published var needsConsent = false
    @Published private(set) var globalError: String?
    @Published private(set) var defaultID: AudioObjectID = 0
    private let intent = RouteRevision()
    private lazy var controller = AudioController(intent: intent)
    private var pendingWork = PendingRouteWork()
    private var draining = false
    @Published private var revision: UInt64 = 0
    private var appliedSequence:UInt64=0
    @Published private var appliedRevision: UInt64?
    @Published private var controllerSleeping = false
    @Published private var hasUnverifiedAudioStart = false
    private var controllerRouteUncertain = true
    private var closed=false
    private var timer:Timer?
    private var observers:[NSObjectProtocol]=[]
    private var saveTask:Task<Void,Never>?
    private let key="AppMixer.Preferences.v1"
    private let pinsKey = "AppMixer.PinnedApplications.v1"
    private let pinnedOrderKey = "AppMixer.PinnedOrder.v1"
    private var pinnedOrder = PinnedOrder()
    @Published private var pinned: [String: PinnedApplication] = [:]
    private var discoveredApps: [AudioApp] = []
    private var consent: AppMixerConsent = .notAsked
    private var appPicker: NSOpenPanel?
    @Published private var audioChangeHistory = AudioChangeHistory()
    init() {
        if let data=UserDefaults.standard.data(forKey:key), let saved=try? JSONDecoder().decode([String:Preference].self,from:data) {
            preferences = restoredRoutingPreferences(saved)
        }
        let pinValue = UserDefaults.standard.object(forKey: pinsKey)
        let storedPins = (pinValue as? Data).flatMap { try? JSONDecoder().decode([String: PinnedApplication].self, from: $0) }
        if let storedPins {
            pinned = storedPins
            savePins() // Re-encoding removes path fields left by older pin records.
        }
        // Unreadable pin metadata cannot tell us whether saved order IDs are ghosts.
        if pinValue == nil || storedPins != nil {
            let storedOrder = UserDefaults.standard.object(forKey: pinnedOrderKey)
            let storedIDs = (storedOrder as? [Any])?.compactMap { $0 as? String } ?? []
            pinnedOrder = PinnedOrder(saved: storedIDs, pins: pinned)
            if (storedOrder != nil || !pinnedOrder.ids.isEmpty), storedOrder as? [String] != pinnedOrder.ids {
                savePinnedOrder()
            }
        }
        enabled=UserDefaults.standard.bool(forKey:"AppMixer.ProcessingEnabled")
        if enabled { consent = .enabled }
        refreshVisibleApps()
        let center=NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName:NSWorkspace.willSleepNotification,object:nil,queue:.main) { [weak self] _ in
            Task { @MainActor in guard let self,!self.closed else { return }; await self.controller.setSleeping(true) }
        })
        observers.append(center.addObserver(forName:NSWorkspace.didWakeNotification,object:nil,queue:.main) { [weak self] _ in
            Task { @MainActor in guard let self,!self.closed else { return }; await self.controller.setSleeping(false) }
        })
        Task { [weak self] in
            guard let self else { return }
            await controller.start { [weak self] snapshot in self?.apply(snapshot) }
            self.request(scan:true)
        }
        timer=Timer.scheduledTimer(withTimeInterval:0.75,repeats:true) { [weak self] _ in
            Task { @MainActor in self?.request(scan:true) }
        }
    }
    func preference(_ app: AudioApp) -> Preference {
        preferences[app.id] ?? Preference(name: app.name, appPath: isPinned(app) ? nil : app.url?.path)
    }
    func routeNotice(for app: AudioApp) -> RouteNotice? {
        currentRouteNotice(statuses[app.id], revision: revision, appliedRevision: appliedRevision)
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
        guard app.controllable, appliedRevision == revision else { return nil }
        return classifyMixerRowIssue(outputUnavailable: isSelectedOutputUnavailable(for: app),
                                     currentNotice: enabled ? routeNotice(for: app) : nil,
                                     rendering: activeRouteIDs.contains(app.id),
                                     globallyBlocked: closed || controllerSleeping || needsConsent
                                         || globalError != nil || permissionNotice != nil)
    }

    func beginVolumeGesture(for app: AudioApp) -> UUID? {
        guard !closed, app.controllable else { return nil }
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
        guard !closed, app.controllable, value.isFinite, (0...100).contains(value) else { return }
        let current = preference(app)
        var history = audioChangeHistory
        guard history.recordVolume(for: app, before: current.volume, after: value,
                                   destination: undoDestination(for: current), gesture: gesture) else { return }
        audioChangeHistory = history
        edit(app, promptForConsent: true, preserveAudioHistory: true) { $0.volume = value }
    }

    func toggleMute(for app: AudioApp) {
        guard !closed, app.controllable else { return }
        let current = preference(app)
        audioChangeHistory.recordMute(for: app, before: current.muted, destination: undoDestination(for: current))
        edit(app, promptForConsent: true, preserveAudioHistory: true) { $0.muted.toggle() }
    }

    var canUndoAudioChange: Bool { audioUndoCandidate() != nil }

    func undoAudioChange() {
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
        guard !closed, !needsConsent, let entry = audioChangeHistory.entry else { return nil }
        let sourceOnline = discoveredApps.contains { $0.id == entry.appID && !$0.processes.isEmpty }
        // Only use saved identity here. Undo must not promote a display name or path
        // from an old row into the routing preferences.
        let app = AudioApp(id: entry.appID, name: preferences[entry.appID]?.name ?? entry.appName,
                           url: nil, processes: [], active: false, sourceDevices: [])
        let current = preference(app)
        let output = AudioUndoOutputContext(preference: current, inventoryIsKnown: undoInventoryIsKnown,
                                            inventoryIsCurrent: appliedRevision == revision,
                                            devices: devices, defaultID: defaultID, processingEnabled: enabled,
                                            sourceOnline: sourceOnline)
        guard let restored = entry.restoredPreference(current, output: output) else { return nil }
        return (app, restored, entry.change)
    }

    func edit(_ app: AudioApp, promptForConsent: Bool = true, _ change: (inout Preference) -> Void) {
        edit(app, promptForConsent: promptForConsent, preserveAudioHistory: false, change)
    }

    private func edit(_ app: AudioApp, promptForConsent: Bool, preserveAudioHistory: Bool,
                      _ change: (inout Preference) -> Void) {
        guard !closed,app.controllable else { return }
        let previous = preference(app)
        var p = previous
        change(&p)
        p.name = app.name
        if !isPinned(app) { p.appPath = app.url?.path ?? p.appPath }
        guard p != previous else { return }
        if !preserveAudioHistory {
            var history = audioChangeHistory
            history.invalidateEdit(for: app.id, before: previous, after: p)
            if history != audioChangeHistory { audioChangeHistory = history }
        }
        if p.customized { preferences[app.id]=p } else { preferences.removeValue(forKey:app.id) }
        if previous.outputUID != p.outputUID {
            activeRouteIDs.remove(app.id)
            if statuses[app.id]?.display != .safetyDetail {
                statuses[app.id] = .init(L10n.text("Switching output · playback is not verified"), display: .transition)
            }
        }
        saveTask?.cancel()
        saveTask=Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
            self?.save()
        }
        if promptForConsent && !app.processes.isEmpty && p.customized && !enabled { needsConsent=true }
        request(scan:false)
    }
    func reset(_ app:AudioApp) { edit(app) { $0.volume=100; $0.muted=false; $0.outputUID=nil; $0.outputName=nil } }
    func isPinned(_ app: AudioApp) -> Bool { pinned[app.id] != nil }

    var orderedPinnedApps: [AudioApp] { apps.filter { isPinned($0) } }

    func canMovePinnedApp(_ id: AudioApp.ID, by offset: Int) -> Bool {
        !closed && pinnedOrder.canMove(id, by: offset)
    }

    func movePinnedApp(_ id: AudioApp.ID, by offset: Int) {
        guard !closed, pinnedOrder.move(id, by: offset) else { return }
        savePinnedOrder()
        refreshVisibleApps()
    }

    func togglePinned(_ app: AudioApp) {
        guard !closed, app.controllable, apps.contains(where: { $0.id == app.id }) else { return }
        if isPinned(app) { pinned.removeValue(forKey: app.id) }
        else { pinned[app.id] = PinnedApplication(app) }
        pinSetDidChange()
    }

    func chooseApplicationToPin() {
        guard !closed, appPicker == nil else { return }
        let panel = NSOpenPanel()
        panel.title = L10n.text("Add Favorite App…")
        panel.prompt = L10n.text("Add App")
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsOtherFileTypes = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        appPicker = panel
        NSApp.activate()
        panel.begin { [weak self, weak panel] response in
            guard let self, let panel, self.appPicker === panel else { return }
            self.appPicker = nil
            guard !self.closed, response == .OK else { return }
            guard let candidate = PinCandidate(selectedURL: panel.url, excludedBundleID: Bundle.main.bundleIdentifier) else {
                self.showPinNotice(L10n.text("This app cannot be pinned. Choose another local app with a valid bundle identifier."))
                return
            }
            guard candidate.insert(into: &self.pinned) else {
                self.showPinNotice(L10n.text("This app is already pinned."))
                return
            }
            self.pinSetDidChange()
        }
    }

    private func showPinNotice(_ message: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: L10n.text("OK"))
        alert.runModal()
    }

    private func pinSetDidChange() {
        pinnedOrder = PinnedOrder(saved: pinnedOrder.ids, pins: pinned)
        savePins()
        savePinnedOrder()
        refreshVisibleApps()
    }

    private func savePinnedOrder() {
        UserDefaults.standard.set(pinnedOrder.ids, forKey: pinnedOrderKey)
    }

    private func savePins() {
        if let data = try? JSONEncoder().encode(pinned) {
            UserDefaults.standard.set(data, forKey: pinsKey)
        }
    }

    func resetVolume(_ app: AudioApp) { edit(app, promptForConsent: false) { $0.resetVolume() } }

    func deferConsent() { consent = .declined; needsConsent = false }

    func toggleEnabled() {
        guard !closed else { return }
        enabled.toggle()
        if enabled { consent = .enabled }
        UserDefaults.standard.set(enabled, forKey: "AppMixer.ProcessingEnabled")
        request(scan: true, retry: true)
    }

    func copyDiagnostics() {
        let info = Bundle.main.infoDictionary
        let explicit = preferences.values.filter { $0.outputUID != nil }
        let waiting = explicit.filter { decideRoute($0, devices: devices, defaultID: defaultID) == .wait }
        let diagnostic = LocalDiagnostics(
            version: info?["CFBundleShortVersionString"] as? String ?? "unknown",
            build: info?["CFBundleVersion"] as? String ?? "unknown",
            appMixerConsent: consent,
            processingEnabled: enabled,
            visibleOutputCount: devices.count,
            renderingRouteCount: activeRouteIDs.count,
            explicitRouteCount: explicit.count,
            waitingExplicitRouteCount: waiting.count,
            routeStateUncertain: diagnosticRouteIsUncertain(currentRevision: revision, appliedRevision: appliedRevision,
                                                           controllerUncertain: controllerRouteUncertain)
        )
        guard let text = diagnostic.clipboardText() else { return }
        NSPasteboard.general.prepareForNewContents(with: .currentHostOnly)
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func refreshVisibleApps() {
        let rows = pinnedOrder.arrange(visibleAudioApps(discoveredApps, preferences: preferences, pinned: pinned))
        if apps != rows { apps = rows }
    }
    func retry() { request(scan:true,retry:true) }
    private func request(scan:Bool,retry:Bool=false) {
        guard !closed else { return }
        pendingWork.enqueue(scan: scan, retry: retry)
        // A routine scan must not supersede a route currently being prepared.
        if !scan || retry || revision == 0 { revision = intent.advance() }
        guard !draining else { return }
        draining = true
        Task { [weak self] in await self?.drainRequests() }
    }

    private func drainRequests() async {
        defer { draining = false }
        while !closed, let work = pendingWork.take() {
            await controller.update(preferences: preferences, enabled: enabled,
                                    revision: revision, scan: work.scan, retry: work.retry)
        }
    }
    private func apply(_ snapshot:AudioSnapshot) {
        guard !closed,snapshot.revision==revision,snapshot.sequence>appliedSequence else { return }
        appliedSequence=snapshot.sequence
        if appliedRevision != snapshot.revision { appliedRevision = snapshot.revision }
        if controllerSleeping != snapshot.sleeping { controllerSleeping = snapshot.sleeping }
        if hasUnverifiedAudioStart != snapshot.hasUnverifiedAudioStart { hasUnverifiedAudioStart = snapshot.hasUnverifiedAudioStart }
        controllerRouteUncertain = snapshot.routeStateUncertain
        if activeRouteIDs != snapshot.activeRouteIDs { activeRouteIDs=snapshot.activeRouteIDs }
        discoveredApps = snapshot.apps
        refreshVisibleApps()
        if devices != snapshot.devices { devices=snapshot.devices }
        if outputInventoryKnown != snapshot.outputInventoryKnown { outputInventoryKnown = snapshot.outputInventoryKnown }
        if defaultID != snapshot.defaultID { defaultID=snapshot.defaultID }
        if statuses != snapshot.statuses { statuses=snapshot.statuses }
        if globalError != snapshot.error { globalError=snapshot.error }
    }
    private func save() { if let data=try? JSONEncoder().encode(preferences) { UserDefaults.standard.set(data,forKey:key) } }
    func shutdown() async {
        guard !closed else { return }; closed=true
        _ = intent.advance()
        let picker = appPicker
        appPicker = nil
        picker?.cancel(nil)
        timer?.invalidate(); timer=nil; saveTask?.cancel(); save()
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }; observers.removeAll()
        await controller.shutdown()
    }
}
