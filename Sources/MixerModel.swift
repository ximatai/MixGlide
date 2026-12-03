import AppKit
import SwiftUI
import CoreAudio

@MainActor final class MixerModel: ObservableObject {
    @Published private(set) var apps: [AudioApp] = []
    @Published private(set) var devices: [OutputDevice] = []
    @Published private(set) var preferences: [String: Preference] = [:]
    @Published private(set) var activeRouteIDs:Set<String>=[]
    @Published private(set) var statuses: [String: String] = [:]
    @Published private(set) var enabled = false
    @Published var needsConsent = false
    @Published private(set) var globalError: String?
    @Published private(set) var defaultID: AudioObjectID = 0
    private let intent = RouteRevision()
    private lazy var controller = AudioController(intent: intent)
    private var pendingWork = PendingRouteWork()
    private var draining = false
    private var revision:UInt64=0
    private var appliedSequence:UInt64=0
    private var closed=false
    private var timer:Timer?
    private var observers:[NSObjectProtocol]=[]
    private var saveTask:Task<Void,Never>?
    private let key="AppMixer.Preferences.v1"
    init() {
        if let data=UserDefaults.standard.data(forKey:key), let saved=try? JSONDecoder().decode([String:Preference].self,from:data) {
            preferences=saved.mapValues { p in var p=p; p.volume=p.volume.isFinite ? min(100,max(0,p.volume)):100; return p }
        }
        enabled=UserDefaults.standard.bool(forKey:"AppMixer.ProcessingEnabled")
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
    func preference(_ app:AudioApp)->Preference { preferences[app.id] ?? Preference(name:app.name,appPath:app.url?.path) }
    func edit(_ app:AudioApp,_ change:(inout Preference)->Void) {
        guard !closed,app.controllable else { return }
        var p=preference(app); let previousOutput=p.outputUID; change(&p); p.name=app.name; p.appPath=app.url?.path ?? p.appPath
        if p.customized { preferences[app.id]=p } else { preferences.removeValue(forKey:app.id) }
        if previousOutput != p.outputUID {
            activeRouteIDs.remove(app.id)
            statuses[app.id]=L10n.text("Switching output · playback is not verified")
        }
        saveTask?.cancel()
        saveTask=Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(250)) } catch { return }
            self?.save()
        }
        if p.customized && !enabled { needsConsent=true }
        request(scan:false)
    }
    func reset(_ app:AudioApp) { edit(app) { $0.volume=100; $0.muted=false; $0.outputUID=nil; $0.outputName=nil } }
    func toggleEnabled() { guard !closed else { return }; enabled.toggle(); UserDefaults.standard.set(enabled,forKey:"AppMixer.ProcessingEnabled"); request(scan:true,retry:true) }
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
        if activeRouteIDs != snapshot.activeRouteIDs { activeRouteIDs=snapshot.activeRouteIDs }
        if apps != snapshot.apps { apps=snapshot.apps }
        if devices != snapshot.devices { devices=snapshot.devices }
        if defaultID != snapshot.defaultID { defaultID=snapshot.defaultID }
        if statuses != snapshot.statuses { statuses=snapshot.statuses }
        if globalError != snapshot.error { globalError=snapshot.error }
    }
    private func save() { if let data=try? JSONEncoder().encode(preferences) { UserDefaults.standard.set(data,forKey:key) } }
    func shutdown() async {
        guard !closed else { return }; closed=true
        _ = intent.advance()
        timer?.invalidate(); timer=nil; saveTask?.cancel(); save()
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }; observers.removeAll()
        await controller.shutdown()
    }
}
