import SwiftUI
import ServiceManagement

@MainActor struct MixerSettingsView: View {
    @ObservedObject var model: MixerModel
    @ObservedObject var options: StartupOptions
    let showVolumeScenes: () -> Void
    let copyDiagnostics: () -> Bool
    @State private var showingPrivacy = false
    @State private var copied: Bool?
    @State private var copyGeneration = 0
    @State private var confirmation: Change?

    private enum Change {
        case forget(ManagedApp)
        case follow(ManagedApp, String)

        var title: String {
            switch self {
            case .forget(let app): L10n.text("Forget saved volumes for %@?", app.name)
            case .follow(let app, _): L10n.text("Use system output for %@?", app.name)
            }
        }
    }

    enum Page: Hashable { case appearance, general, apps }
    @State private var page = Page.appearance

    #if PRODUCTION_PANEL
    var previewPrivacy: some View { privacyPolicy }

    func previewPage(_ page: Page) -> Self {
        var view = self
        view._page = State(initialValue: page)
        return view
    }
    #endif

    var body: some View {
        VStack(spacing: 0) {
            Picker(L10n.text("Settings…"), selection: $page) {
                Text(L10n.text("Appearance")).tag(Page.appearance)
                Text(L10n.text("General")).tag(Page.general)
                Text(L10n.text("Apps")).tag(Page.apps)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.top, 18)
            Form {
                switch page {
                case .appearance:
                    appearanceControls
                case .general:
                    startupControls
                    diagnostics
                case .apps:
                    Section {
                        Button(action: showVolumeScenes) {
                            HStack {
                                Label(L10n.text("Volume Scenes"), systemImage: "slider.horizontal.3")
                                Spacer()
                                Image(systemName: "arrow.up.forward.square").foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.text("Volume Scenes…"))
                    }
                    managedControls
                }
            }
            .id(page)
            .formStyle(.grouped)
            .toggleStyle(.switch)
        }
        .frame(width: 500, height: 480)
        .background(Color(nsColor: .windowBackgroundColor))
        .preferredColorScheme(model.appearance.palette.scheme)
        .task(id: copyGeneration) {
            guard copied != nil else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = nil
        }
        .onChange(of: page) { copied = nil }
        .sheet(isPresented: $showingPrivacy) { privacyPolicy }
        .alert(confirmation?.title ?? "", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), presenting: confirmation) { change in
            switch change {
            case .forget(let app):
                Button(L10n.text("Forget Volumes"), role: .destructive) { model.forgetSavedVolumes(app.id) }
            case let .follow(app, uid):
                Button(L10n.text("Follow System")) { model.followSystemForSavedApp(app.id, replacing: uid) }
            }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: { change in
            switch change {
            case .forget:
                Text(L10n.text("Device memory will turn off. Current volume and output will stay the same."))
            case .follow:
                Text(L10n.text("Playback may switch to speakers. Volume and mute settings will stay the same."))
            }
        }
    }

    @ViewBuilder private var managedControls: some View {
        let rows = model.managedApps
        let nameCounts = Dictionary(grouping: rows, by: \.name).mapValues(\.count)
        Section {
            if rows.isEmpty {
                Text(L10n.text("Apps appear here when you pin, ignore, remember volume or choose an output for them."))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(rows) { app in
                    managedRow(app, duplicate: nameCounts[app.name, default: 0] > 1)
                }
            }
        } header: {
            Text(L10n.text("App Settings"))
        } footer: {
            if rows.contains(where: { $0.ignored }) {
                Text(L10n.text("Restoring an app reapplies its saved volume and output."))
            }
        }
    }

    private func managedRow(_ app: ManagedApp, duplicate: Bool) -> some View {
        let name = duplicate ? app.name + " · " + app.id : app.name
        let summary = [
            app.ignored ? L10n.text("Ignored") : nil,
            app.pinned ? L10n.text("Pinned") : nil,
            app.remembersVolume ? L10n.text("Device Memory") : nil,
            app.outputUID == nil ? nil : app.outputName ?? L10n.text("Selected device")
        ].compactMap { $0 }.joined(separator: " · ")
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).lineLimit(1).truncationMode(.middle)
                Text(summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .help(app.id)
            Spacer(minLength: 0)
            if app.ignored {
                Button(L10n.text("Restore")) { model.restoreIgnoredApp(app.id) }
                    .accessibilityLabel(L10n.text("Restore %@", name))
            }
            if app.pinned || app.remembersVolume || app.outputUID != nil {
                Menu {
                    if app.pinned {
                        Button(L10n.text("Unpin App")) { model.unpinSavedApp(app.id) }
                    }
                    if let uid = app.outputUID {
                        Button(L10n.text("Follow System")) { confirmation = .follow(app, uid) }
                    }
                    if app.remembersVolume {
                        Button(L10n.text("Forget Volumes"), role: .destructive) { confirmation = .forget(app) }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3).frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(L10n.text("Actions and output for %@", name))
            }
        }
        .disabled(model.sceneChangePending)
    }

    @ViewBuilder private var appearanceControls: some View {
        Section(L10n.text("Panel Layout")) {
            HStack(spacing: 14) {
                layoutOption(.capsule, L10n.text("Capsule"))
                layoutOption(.classic, L10n.text("Classic"))
            }
            .padding(.vertical, 6)
        }
        Section {
            Picker(L10n.text("Color Scheme"), selection: $model.appearance.palette) {
                Text(L10n.text("System")).tag(MixerAppearance.Palette.system)
                Text(L10n.text("Light")).tag(MixerAppearance.Palette.light)
                Text(L10n.text("Dark")).tag(MixerAppearance.Palette.dark)
            }
            .pickerStyle(.segmented)
            Toggle(L10n.text("Show Percentages"), isOn: $model.appearance.showPercent)
            Toggle(L10n.text("Show System Audio Processes"), isOn: $model.appearance.showSystemAudioProcesses)
                .help(L10n.text("Show background services such as system sounds and Control Center in the panel."))
            Toggle(isOn: Binding(
                get: { model.liveMetersEnabled },
                set: { if $0 != model.liveMetersEnabled { model.toggleLiveMeters() } }
            )) {
                HStack {
                    Text(L10n.text("Live Levels"))
                    Spacer()
                    Text(L10n.text("Until quit")).font(.callout).foregroundStyle(.secondary)
                }
            }
            .accessibilityLabel(L10n.text("Live Levels"))
            .accessibilityHint(L10n.text("Until quit"))
            if model.appearance.layout == .capsule {
                MeterStylePicker(selection: $model.appearance.meterStyle)
            }
        }
    }

    private func previewLights(_ volume: Int) -> MeterLights {
        let style = model.appearance.meterStyle
        var lights = MeterLights(style: style)
        let scale = 0.55 + Float(volume) / 180
        lights.update(style.regions(MeterLights.previewBands(scale)), elapsed: 0.18)
        lights.update(style.regions(MeterLights.previewBands(scale * 0.7)), elapsed: 0.065)
        return lights
    }

    private func layoutOption(_ layout: MixerAppearance.Layout, _ title: String) -> some View {
        let selected = model.appearance.layout == layout
        return Button {
            model.appearance.layout = layout
        } label: {
            VStack(spacing: 7) {
                VStack(spacing: 6) {
                    HStack(spacing: 5) {
                        Text(L10n.text("System Output")).fontWeight(.medium)
                        Image(systemName: "chevron.down").font(.system(size: 7))
                        Spacer()
                        Image(systemName: "speaker.wave.2.fill")
                    }
                    .font(.system(size: 10))
                    .padding(.horizontal, 6)
                    Divider()
                    ForEach([65, 38, 82], id: \.self) { volume in
                        HStack(spacing: 6) {
                            if layout == .classic && model.liveMetersEnabled {
                                Capsule().fill(.secondary.opacity(0.18))
                                    .frame(width: 2, height: 14)
                                    .overlay(alignment: .bottom) {
                                        Capsule().fill(.teal).frame(height: volume == 65 ? 10 : volume == 38 ? 5 : 8)
                                    }
                            }
                            Image(systemName: volume == 65 ? "safari.fill" : volume == 38 ? "music.note" : "message.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 16, height: 16)
                                .background(volume == 65 ? Color.blue : volume == 38 ? .pink : .green,
                                            in: RoundedRectangle(cornerRadius: 4))
                            Text(volume == 65 ? "Safari" : volume == 38 ? L10n.text("Music") : L10n.text("Messages"))
                                .font(.system(size: 9, weight: .medium))
                                .lineLimit(1).minimumScaleFactor(0.85)
                                .frame(width: layout == .classic ? 47 : nil, alignment: .leading)
                            if layout == .classic {
                                GeometryReader { g in
                                    Capsule().fill(.secondary.opacity(0.18))
                                        .overlay(alignment: .leading) {
                                            Capsule().fill(Color.accentColor).frame(width: g.size.width * CGFloat(volume) / 100)
                                                .overlay(alignment: .trailing) {
                                                    Circle().fill(.white).frame(width: 7, height: 7).shadow(radius: 1)
                                                }
                                        }
                                }.frame(height: 3)
                            } else {
                                Spacer(minLength: 0)
                            }
                            if model.appearance.showPercent {
                                Text(L10n.percent(Double(volume))).font(.system(size: 9).monospacedDigit())
                            }
                            if layout == .classic {
                                Image(systemName: "speaker.wave.2.fill").font(.system(size: 8)).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 7).frame(height: 22)
                        .background {
                            if layout == .capsule {
                                CapsuleRail(fraction: CGFloat(volume) / 100, muted: false, hovered: false, selected: false)
                                    .overlay {
                                        GeometryReader { proxy in
                                            CapsuleLevel(style: model.appearance.meterStyle, lights: previewLights(volume),
                                                foreground: [CGRect(x: 0, y: 0, width: 60, height: 22),
                                                    CGRect(x: proxy.size.width - 32, y: 0, width: 32, height: 22)])
                                        }
                                    }
                            }
                        }
                    }
                }
                .padding(.horizontal, 11).padding(.vertical, 11)
                .background { MixerSurface().clipShape(RoundedRectangle(cornerRadius: 12)) }
                .shadow(color: .black.opacity(0.07), radius: 4, y: 2)
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? Color.accentColor : .secondary.opacity(0.25), lineWidth: selected ? 1.5 : 0.75))
                Text(title).fontWeight(selected ? .semibold : .regular)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var startupControls: some View {
        Section(L10n.text("Startup and Shortcuts")) {
            VStack(alignment: .leading, spacing: 6) {
                Toggle(L10n.text("Launch at Login"), isOn: Binding(
                    get: { options.login == .enabled || options.login == .approvalRequired },
                    set: options.setLogin
                ))
                .disabled(!options.canManageLogin || options.login == .unavailable)
                loginGuidance.font(.callout).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: Binding(get: { options.shortcutRequested }, set: options.setShortcut)) {
                    HStack {
                        Text(L10n.text("Show or Hide Mixer"))
                        Spacer()
                        Text(PanelShortcut.label).monospaced()
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 5))
                    }
                }
                .accessibilityLabel(L10n.text("Show or Hide Mixer") + " " + PanelShortcut.label)
                if options.shortcutRequested && options.shortcut != .registered {
                    HStack {
                        Text(options.shortcut == .conflict
                             ? L10n.text("The panel shortcut is already registered by another app.")
                             : L10n.text("Could not register the panel shortcut."))
                            .font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button(L10n.text("Retry")) { options.setShortcut(true) }
                    }
                }
            }
        }
    }

    private var diagnostics: some View {
        Section {
            HStack {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().frame(width: 32, height: 32).accessibilityHidden(true)
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                   let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                    Text(verbatim: "MixGlide \(version) (\(build))").monospacedDigit()
                }
                Spacer()
                Button(L10n.text("Privacy Policy")) { showingPrivacy = true }
                    .buttonStyle(.link)
                Button {
                    copied = copyDiagnostics()
                    copyGeneration &+= 1
                } label: {
                    ZStack {
                        Text(L10n.text("Copy Diagnostics")).opacity(copied == nil ? 1 : 0)
                        if let copied {
                            Text(copied ? L10n.text("Copied") : L10n.text("Copy failed"))
                        }
                    }
                }
                .controlSize(.small)
                .accessibilityLabel(L10n.text("Copy Diagnostics"))
                .accessibilityValue(copied.map { $0 ? L10n.text("Copied") : L10n.text("Copy failed") } ?? "")
            }
        } footer: {
            Text(L10n.text("Copies version, processing status and route counts. No app names, device names or audio are included."))
        }
    }

    private var privacyPolicy: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("Privacy Policy")).font(.title2.bold())
            Text(L10n.text("Audio stays on your Mac")).font(.headline)
            Text(L10n.text("MixGlide reads app and output information to show the mixer. Adjusting app audio, software volume and live levels use system audio in memory. MixGlide never uses the microphone, saves recordings, tracks you or sends data to a server."))
            Text(L10n.text("Settings and diagnostics")).font(.headline)
            Text(L10n.text("Your app and device identifiers, names, app paths, sound settings and scenes stay in local preferences until changed or removed. Only you can choose to copy a diagnostic summary. It contains no audio, app names or device names."))
            Text(L10n.text("Your controls")).font(.headline)
            Text(L10n.text("Pause processing, turn off software volume and live levels, or quit to stop all processing. Original playback may be louder. Revoke system audio access in System Settings under Privacy & Security."))
            HStack {
                Spacer()
                Button(L10n.text("Done")) { showingPrivacy = false }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(width: 448)
        .onExitCommand { showingPrivacy = false }
    }

    @ViewBuilder private var loginGuidance: some View {
        if !options.canManageLogin {
            Text(L10n.text("Move MixGlide to Applications to manage launch at login."))
                .font(.callout).foregroundStyle(.secondary)
        } else if options.login == .approvalRequired {
            Text(L10n.text("Launch at login needs approval in System Settings."))
        } else if options.login == .unavailable {
            Text(L10n.text("The login item is unavailable for this copy of MixGlide."))
        }
        if options.loginChangeFailed { Text(L10n.text("Could not change launch at login.")) }
        if options.login == .approvalRequired || options.loginChangeFailed ||
            (options.canManageLogin && options.login == .unavailable) {
            Button(L10n.text("Open Login Items Settings")) { SMAppService.openSystemSettingsLoginItems() }
                .buttonStyle(.bordered).controlSize(.small).foregroundStyle(.primary)
        }
    }
}
