import SwiftUI
import AppKit

@MainActor struct MixerPanel: View {
    @ObservedObject var model: MixerModel
    @State private var dragRows: [AudioApp]?
    @State private var selectedAppID: AudioApp.ID?
    @FocusState private var rowNavigationFocused: Bool

    private var rows: [AudioApp] { dragRows ?? model.apps }
    private var selectedRow: AudioApp? { rows.first { $0.id == selectedAppID } ?? rows.first }

    var body: some View {
        let keyboardSelection = rowNavigationFocused ? selectedRow : nil

        VStack(alignment: .leading, spacing: 8) {
            Text("AppMixer")
                .font(.headline)
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .focusable()
                .focused($rowNavigationFocused)
                .focusEffectDisabled()
                .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .escape],
                            phases: [.down, .repeat], action: handleNavigationKey)
                .accessibilityValue(keyboardSelection?.name ?? "")
                .accessibilityHint(L10n.text("Use the up and down arrows to select an app, and the left and right arrows to change its volume."))
                .contextMenu {
                    Button(L10n.text("Add Favorite App…")) { model.chooseApplicationToPin() }
                    Divider()
                    Button(model.enabled ? L10n.text("Pause audio processing") : L10n.text("Enable audio processing")) {
                        if model.enabled {
                            model.toggleEnabled()
                        } else {
                            model.needsConsent = true
                        }
                    }
                    Button(L10n.text("Retry")) { model.retry() }
                    Button(L10n.text("Copy Diagnostics")) { model.copyDiagnostics() }
                    Divider()
                    Button(L10n.text("Quit AppMixer")) { NSApplication.shared.terminate(nil) }
                }
            if let error = model.globalError {
                Text(error).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12)
            }
            if rows.isEmpty {
                Text(L10n.text("Apps appear here when they play audio."))
                    .foregroundStyle(.secondary)
                    .font(.callout)
                    .frame(maxWidth: .infinity, minHeight: 72)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rows) { app in
                                AppRow(model: model, app: app, keyboardSelected: keyboardSelection?.id == app.id) { editing in
                                    dragRows = editing ? model.apps : nil
                                }
                                .id(app.id)
                                if app.id != rows.last?.id {
                                    Divider().padding(.leading, 42)
                                }
                            }
                        }
                    }
                    .onChange(of: selectedRow?.id) { _, id in
                        if rowNavigationFocused, let id { proxy.scrollTo(id) }
                    }
                    .onChange(of: rowNavigationFocused) { _, focused in
                        if focused, let id = selectedRow?.id { proxy.scrollTo(id) }
                    }
                }
                .frame(height: min(420, CGFloat(rows.count * 44 + rows.filter {
                    !$0.controllable || (model.preference($0).customized && !model.activeRouteIDs.contains($0.id))
                }.count * 52)))
            }
        }
        .padding(10)
        .frame(width: 680)
        .defaultFocus($rowNavigationFocused, true)
        .onDisappear {
            dragRows = nil
            selectedAppID = nil
        }
        .alert(L10n.text("Let AppMixer process the audio of the apps you choose?"), isPresented: $model.needsConsent) {
            Button(L10n.text("Start processing")) {
                if !model.enabled { model.toggleEnabled() }
            }
            Button(L10n.text("Don't Enable"), role: .cancel) { model.deferConsent() }
        } message: {
            Text(L10n.text("macOS will ask for permission to record system audio. AppMixer adjusts audio in memory. It does not use the microphone, save recordings, or upload audio. If you deny access, allow AppMixer in System Settings under Privacy & Security → Screen & System Audio Recording, then quit and reopen the app."))
        }
        .background {
            Button(L10n.text("Quit AppMixer")) { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
                .hidden()
                .accessibilityHidden(true)
        }
    }

    private func handleNavigationKey(_ press: KeyPress) -> KeyPress.Result {
        guard rowNavigationFocused, !model.needsConsent, press.modifiers.isEmpty else { return .ignored }
        if press.key == .escape {
            // Only dismiss the panel that received this key, with native menus and controls outside this focus.
            guard let panel = NSApp.currentEvent?.window, panel.isKeyWindow else { return .ignored }
            panel.orderOut(nil)
            return .handled
        }
        let apps = rows
        guard let app = selectedRow, let index = apps.firstIndex(where: { $0.id == app.id }) else {
            return .ignored
        }
        switch press.key {
        case .upArrow, .downArrow:
            let offset = press.key == .upArrow ? -1 : 1
            let next = min(apps.count - 1, max(0, index + offset))
            selectedAppID = apps[next].id
        case .leftArrow, .rightArrow:
            guard app.controllable else { return .ignored }
            // A held key should never adjust a different app after the chosen row disappears.
            guard press.phase != .repeat || selectedAppID == app.id else { return .handled }
            selectedAppID = app.id
            let offset = press.key == .leftArrow ? -1.0 : 1.0
            let current = model.preference(app).volume
            let next = min(100, max(0, current + offset))
            if next != current { model.edit(app) { $0.volume = next } }
        default:
            return .ignored
        }
        return .handled
    }
}

@MainActor struct AppRow: View {
    @ObservedObject var model: MixerModel
    let app: AudioApp
    var keyboardSelected = false
    var onEditingVolume: (Bool) -> Void = { _ in }

    private var preference: Preference { model.preference(app) }

    var body: some View {
        let preference = preference
        let percent = L10n.percent(preference.volume)

        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Group {
                    if let url = app.url {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
                    } else {
                        Image(systemName: "app").resizable()
                    }
                }
                .frame(width: 22, height: 22)
                .accessibilityHidden(true)

                Text(app.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .frame(width: 104, alignment: .leading)
                    .help(app.name)
                    .accessibilityLabel(app.active ? L10n.text("%@, output active", app.name) : L10n.text("%@, idle", app.name))

                Slider(value: Binding(get: { self.preference.volume }, set: { value in
                    model.edit(app) { $0.volume = value }
                }), in: 0...100, step: 1, onEditingChanged: onEditingVolume)
                .frame(width: 180)
                .opacity(preference.muted ? 0.4 : 1)
                .accessibilityLabel(L10n.text("Volume for %@", app.name))
                .accessibilityValue(preference.muted ? L10n.text("%@ when unmuted", percent) : percent)
                .disabled(!app.controllable)

                Text(percent)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: 48, alignment: .trailing)
                    .accessibilityHidden(true)

                Button { model.edit(app) { $0.muted.toggle() } } label: {
                    Image(systemName: preference.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(width: 20, height: 25)
                }
                .buttonStyle(.borderless)
                .disabled(!app.controllable)
                .accessibilityLabel(preference.muted ? L10n.text("Unmute %@", app.name) : L10n.text("Mute %@", app.name))
                .help(preference.muted ? L10n.text("Unmute and restore %@", percent) : L10n.text("Mute"))

                outputMenu
            }
            if let notice {
                HStack(alignment: .top, spacing: 6) {
                    Text(notice)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if model.enabled && app.controllable {
                        Button(L10n.text("Retry")) { model.retry() }
                            .font(.caption2)
                            .buttonStyle(.borderless)
                    }
                }
                .padding(.leading, 33)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 9)
        .background {
            if keyboardSelected {
                RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.12))
            }
        }
        .contextMenu {
            Button(model.isPinned(app) ? L10n.text("Unpin App") : L10n.text("Pin App")) { model.togglePinned(app) }
                .disabled(!app.controllable)
            Divider()
            Button(L10n.text("Reset Volume")) { model.resetVolume(app) }
                .disabled(!app.controllable || (preference.volume == 100 && !preference.muted))
            Button(L10n.text("Restore defaults")) { model.reset(app) }
                .disabled(!preference.customized || !app.controllable)
        }
    }

    private var outputMenu: some View {
        let output = outputLabel
        let missing = preference.outputUID.map { uid in !model.devices.contains(where: { $0.uid == uid }) } ?? false
        let accessibilityOutput = missing ? L10n.text("%@ · unavailable", output) : output
        let status = model.statuses[app.id] ?? L10n.text("Checking…")
        let explanation: String
        if !preference.customized {
            explanation = L10n.text("Output: %1$@\n%2$@", accessibilityOutput, status)
        } else if preference.outputUID == nil {
            explanation = L10n.text("Following System: %1$@\n%2$@", accessibilityOutput, status)
        } else {
            explanation = L10n.text("Selected Output: %1$@\n%2$@", accessibilityOutput, status)
        }

        return Menu {
            Button { model.edit(app) { $0.outputUID = nil; $0.outputName = nil } } label: {
                if preference.outputUID == nil {
                    Label(L10n.text("Follow System"), systemImage: "checkmark")
                } else {
                    Text(L10n.text("Follow System"))
                }
            }
            .accessibilityAddTraits(preference.outputUID == nil ? .isSelected : [])
            Divider()
            ForEach(model.devices) { device in
                Button { model.edit(app) { $0.outputUID = device.uid; $0.outputName = device.name } } label: {
                    if preference.outputUID == device.uid {
                        Label(device.name, systemImage: "checkmark")
                    } else {
                        Text(device.name)
                    }
                }
                .accessibilityAddTraits(preference.outputUID == device.uid ? .isSelected : [])
                .disabled(device.hasPhysicalInput)
                .help(device.hasPhysicalInput ? L10n.text("Outputs with physical input streams are unsupported until tap stream identity is verified") : device.name)
            }
            if let uid = preference.outputUID, !model.devices.contains(where: { $0.uid == uid }) {
                Text(L10n.text("%@ · unavailable", output))
            }
        } label: {
            HStack(spacing: 4) {
                if missing { Image(systemName: "exclamationmark.circle").accessibilityHidden(true) }
                Text(output).lineLimit(1).truncationMode(.tail)
            }
            .font(.system(size: 12))
            .frame(maxWidth: 96, alignment: .leading)
        }
        .menuStyle(.borderlessButton)
        .frame(width: 118, alignment: .leading)
        .disabled(!app.controllable)
        .accessibilityLabel(L10n.text("Output for %@", app.name))
        .accessibilityValue(explanation)
        .help(explanation)
    }

    private var outputLabel: String {
        if let uid = preference.outputUID {
            return model.devices.first(where: { $0.uid == uid })?.name ?? preference.outputName ?? L10n.text("Selected device")
        }
        if !preference.customized, app.sourceDevices.count == 1,
           let source = model.devices.first(where: { app.sourceDevices.contains($0.id) }) {
            return source.name
        }
        return model.devices.first(where: { $0.id == model.defaultID })?.name ?? L10n.text("Follow System")
    }

    private var notice: String? {
        if !app.controllable { return model.statuses[app.id] }
        guard preference.customized, !model.activeRouteIDs.contains(app.id) else { return nil }
        return model.statuses[app.id] ?? L10n.text("Checking…")
    }
}

@MainActor final class AppDelegate:NSObject,NSApplicationDelegate {
    var model:MixerModel?
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        Task { await model.shutdown(); sender.reply(toApplicationShouldTerminate:true) }
        return .terminateLater
    }
}
@main @MainActor struct AppMixerApp:App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model:MixerModel
    init() {
        if CommandLine.arguments.contains("--self-test") { exit(Int32(runSelfTests())) }
        if CommandLine.arguments.contains("--inventory") { printInventory(); exit(0) }
        if CommandLine.arguments.contains("--acceptance-check") {
            let speaker = OutputDevice(id: 10, uid: "speaker", name: "Speaker")
            let duplex = OutputDevice(id: 20, uid: "headset", name: "Headset", hasPhysicalInput: true)
            let preference = Preference(outputUID: duplex.uid, name: "Probe")
            let report: [String: Any] = [
                "permissionDenied": audioStartFailure(kAudioHardwareIllegalOperationError).localizedDescription,
                "missingExplicitWaits": decideRoute(preference, devices: [speaker], defaultID: speaker.id) == .wait,
                "duplexRejected": decideRoute(preference, devices: [speaker, duplex], defaultID: speaker.id) == .wait
                    && decideRoute(Preference(name: "Probe"), devices: [speaker, duplex], defaultID: duplex.id) == .wait
            ]
            let data = try! JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
            print(String(decoding: data, as: UTF8.self))
            exit(0)
        }
        if CommandLine.arguments.contains("--localization-check") {
            let report:[String:String]=[
                "menu":L10n.text("Follow System"),
                "voiceover":L10n.text("Volume for %@","TestApp"),
                "percentage":L10n.percent(37),
                "permission":Bundle.main.object(forInfoDictionaryKey:"NSAudioCaptureUsageDescription") as? String ?? "",
                "error":HALFailure(operation:L10n.text("Create process tap"),code:-6).localizedDescription
            ]
            let data=try! JSONSerialization.data(withJSONObject:report,options:[.sortedKeys])
            print(String(decoding:data,as:UTF8.self)); exit(0)
        }
        let instance=MixerModel()
        _model=StateObject(wrappedValue:instance)
        delegate.model=instance
    }
    var body:some Scene {
        MenuBarExtra("AppMixer",systemImage:"slider.horizontal.3") {
            MixerPanel(model:model)
        }.menuBarExtraStyle(.window)
    }
}
func printInventory() {
    print("AppMixer inventory (no taps or recording started)")
    print("Default output ID: \(HAL.defaultOutput())")
    do {
        for d in try HAL.devices() { print("OUTPUT id=\(d.id) uid=\(d.uid) name=\(d.name) duplexUnsupported=\(d.hasPhysicalInput)") }
        for a in try HAL.apps() { print("APP bundle=\(a.id) name=\(a.name) outputIO=\(a.active) processObjects=\(a.processes.sorted()) devices=\(a.sourceDevices.sorted())") }
    } catch { print("ERROR: \(error.localizedDescription)") }
}
func runSelfTests()->Int {
    guard AMSelfTest()==0 else { print("DSP FAIL"); return 1 }
    let devices=[OutputDevice(id:11,uid:"speakers",name:"Speaker"),OutputDevice(id:12,uid:"headphones",name:"Headphones")]
    var p=Preference(name:"Test")
    guard decideRoute(p,devices:devices,defaultID:11) == .follow(11) else { return 2 }
    p.volume=37; p.muted=true
    guard p.gain==0 && p.volume==37 else { return 3 }
    p.muted=false
    guard abs(p.gain-0.37)<0.0001 else { return 4 }
    p.outputUID="headphones"
    guard decideRoute(p,devices:devices,defaultID:11) == .explicit(12), decideRoute(p,devices:[devices[0]],defaultID:11) == .wait else { return 5 }
    p.outputUID=nil
    guard decideRoute(p,devices:devices,defaultID:12) == .follow(12) else { return 6 }
    do { let data=try JSONEncoder().encode(p); guard try JSONDecoder().decode(Preference.self,from:data)==p else { return 7 } } catch { return 8 }
    print("MODEL PASS: follow system, explicit UID, disconnected wait (no speaker fallback), mute restoration, Codable roundtrip")
    return 0
}
