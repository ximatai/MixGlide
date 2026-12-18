import SwiftUI
import Carbon
import ServiceManagement

@MainActor struct MixerSettingsView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var showsMeterStyle: Bool {
        model.appearance.showsMeterStyle(liveMetersEnabled: model.liveMetersEnabled)
    }
    private var ramp: ThemeColor.Ramp { model.appearance.themeColor.ramp(in: scheme) }
    @ObservedObject var model: MixerModel
    @ObservedObject var options: StartupOptions
    @ObservedObject var updates: UpdateController
    let showVolumeScenes: () -> Void
    let copyDiagnostics: @MainActor () async -> Bool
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
    @State private(set) var page = Page.appearance

    #if PRODUCTION_PANEL
    var previewPrivacy: some View { privacyPolicy }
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
                    softwareUpdate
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
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: showsMeterStyle)
        }
        .frame(width: 500, height: 616)
        .tint(model.appearance.themeColor.controlTint)
        .preferredColorScheme(model.appearance.palette.scheme)
        .task(id: copyGeneration) {
            guard copied != nil else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = nil
        }
        .onChange(of: page) { copied = nil }
        .sheet(isPresented: $options.recordingShortcut) { PanelShortcutEditor(options: options) }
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
                Text(L10n.text("Apps appear here when you favorite, ignore, remember volume or choose an output for them."))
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
            app.pinned ? L10n.text("Favorite") : nil,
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
                        Button(L10n.text("Remove from Favorites")) { model.unpinSavedApp(app.id) }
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
            themeChoices
            symbolChoices(L10n.text("Menu Bar Icon"), options: MixGlideMark.allCases,
                          selection: $model.appearance.menuBarIcon, title: \.title) { icon in
                Image(nsImage: icon.statusImage(inUse: false)).renderingMode(.template)
                    .foregroundStyle(.primary)
            }
            Toggle(L10n.text("Show Percentages"), isOn: $model.appearance.showPercent)
            Toggle(L10n.text("Show System Audio Processes"), isOn: $model.appearance.showSystemAudioProcesses)
                .help(L10n.text("Show background services such as system sounds and Control Center in the panel."))
            Toggle(L10n.text("Live Levels"), isOn: Binding(
                get: { model.liveMetersEnabled },
                set: { if $0 != model.liveMetersEnabled { model.toggleLiveMeters() } }
            ))
            .help(L10n.text("Monitor live levels only while the mixer panel is open."))
            .accessibilityHint(L10n.text("Monitor live levels only while the mixer panel is open."))
            if showsMeterStyle {
                styleChoices
                    .transition(.opacity.combined(with: .offset(y: -4)))
            }
        }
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
                    .padding(.bottom, 6)
                    ForEach([65, 38, 82], id: \.self) { volume in
                        HStack(spacing: 6) {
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
                                            Capsule().fill(ramp.accent).frame(width: g.size.width * CGFloat(volume) / 100)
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
                                    .environment(\.mixerRamp, ramp)
                            }
                        }
                    }
                }
                .padding(.horizontal, 11).padding(.vertical, 11)
                .background { MixerSurface(outline: RoundedRectangle(cornerRadius: 12)).allowsHitTesting(false) }
                .shadow(color: .black.opacity(0.07), radius: 4, y: 2)
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? ramp.accent : .secondary.opacity(0.25), lineWidth: selected ? 1.5 : 0.75))
                Text(title).fontWeight(selected ? .semibold : .regular)
                    .foregroundStyle(selected ? ramp.accent : Color.secondary)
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
                    get: { options.login.isOn },
                    set: options.setLogin
                ))
                .disabled(!options.canManageLogin || options.login == .unavailable)
                loginGuidance.font(.callout).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L10n.text("Show or Hide Mixer"))
                    Spacer()
                    Button { options.recordingShortcut = true } label: {
                        Label(options.panelKey.label, systemImage: "pencil").monospacedDigit()
                    }
                    .buttonStyle(.bordered)
                    .help(L10n.text("Change Shortcut"))
                    .accessibilityLabel(L10n.text("Change Shortcut"))
                    .accessibilityValue(options.panelKey.label)
                    Toggle(L10n.text("Show or Hide Mixer"), isOn: Binding(
                        get: { options.shortcutRequested }, set: options.setShortcut
                    )).labelsHidden()
                }
                if options.shortcut == .conflict && options.microphoneRegistration == .registered && options.panelKey == .microphone {
                    Text(L10n.text("Shortcut in use. Try another combination."))
                        .font(.callout).foregroundStyle(.secondary)
                } else if options.shortcutRequested && options.shortcut != .registered {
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
            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: Binding(get: { options.microphoneRegistration == .registered },
                                     set: options.setMicrophoneShortcut)) {
                    HStack {
                        Text(L10n.text("Toggle microphone mute"))
                        Spacer()
                        Text(PanelKey.microphone.label).foregroundStyle(.secondary)
                    }
                }
                if let registration = options.microphoneRegistration, registration != .registered {
                    HStack {
                        Text(L10n.text("Microphone shortcut unavailable. Check for a conflict."))
                        Button(L10n.text("Retry")) { options.setMicrophoneShortcut(true) }
                    }.font(.callout).foregroundStyle(.secondary)
                } else {
                    Text(L10n.text("Controls the default input device if it supports mute. Apps using another input are unaffected."))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var softwareUpdate: some View {
        Section(L10n.text("Software Update")) {
            HStack {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().frame(width: 32, height: 32).accessibilityHidden(true)
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                   let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                    Text(verbatim: "MixGlide \(version) (\(build))").monospacedDigit()
                }
                Spacer()
                if updates.availability == .ready {
                    Button(updates.actionTitle, action: updates.check)
                        .disabled(!updates.canCheck)
                } else {
                    Link(L10n.text("View Releases on GitHub"), destination: UpdateController.releases)
                }
            }
            if updates.availability == .ready {
                Toggle(L10n.text("Automatically Check for Updates"), isOn: Binding(
                    get: { updates.automaticallyChecks }, set: updates.setAutomaticChecks
                ))
                HStack {
                    if let last = updates.lastCheck {
                        Text(L10n.text("Last check attempt %@", last.formatted(date: .abbreviated, time: .shortened)))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Link(L10n.text("View Releases on GitHub"), destination: UpdateController.releases)
                }
                .font(.callout)
            } else {
                Text(updates.availability == .local
                     ? L10n.text("Local builds do not check for updates.")
                     : L10n.text("Updates are unavailable. Download the latest release from GitHub."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var diagnostics: some View {
        Section {
            HStack {
                Button(L10n.text("Privacy Policy")) { showingPrivacy = true }
                    .buttonStyle(.link)
                Spacer()
                Button {
                    Task { @MainActor in
                        copied = await copyDiagnostics()
                        copyGeneration &+= 1
                    }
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
            Text(L10n.text("Copies version, processing status, route counts, output formats and error codes. No names, identifiers or audio."))
        }
    }

    private var privacyPolicy: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("Privacy Policy")).font(.title2.bold())
            Text(L10n.text("Audio stays on your Mac")).font(.headline)
            Text(L10n.text("MixGlide reads app and device information to show the mixer. Adjusting app audio, software volume and live levels use system audio in memory. MixGlide never captures microphone audio, saves recordings, tracks you or uploads audio."))
            Text(L10n.text("Settings and diagnostics")).font(.headline)
            Text(L10n.text("Your app and device identifiers, names, app paths, sound settings and scenes stay in local preferences until changed or removed. Only you can choose to copy a diagnostic summary. It contains no audio, app names or device names."))
            Text(L10n.text("Software Update")).font(.headline)
            Text(L10n.text("Update checks contact GitHub and include the app version. Automatic checks are optional. Updates are installed only with your approval."))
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
        if options.canManageLogin && options.loginChangeFailed && options.login != .unavailable {
            HStack {
                Text(L10n.text("Could not change launch at login."))
                Button(L10n.text("Retry")) { options.setLogin(!options.login.isOn) }
                    .buttonStyle(.bordered).controlSize(.small)
            }
        }
        if options.canManageLogin && (options.login == .approvalRequired || options.login == .unavailable) {
            Button(L10n.text("Open Login Items Settings")) { SMAppService.openSystemSettingsLoginItems() }
                .buttonStyle(.bordered).controlSize(.small).foregroundStyle(.primary)
        }
    }
}

private extension MixerSettingsView {
    var styleChoices: some View {
        symbolChoices(L10n.text("Level Style"), options: MixerAppearance.MeterStyle.allCases,
                      selection: $model.appearance.meterStyle, title: \.title) { style in
            MeterStyleSymbol(style: style, ramp: ramp).frame(width: 52, height: 20)
        }
    }

    private func symbolChoices<Value: Hashable>(_ name: String, options: [Value], selection: Binding<Value>,
                                                title: KeyPath<Value, String>,
                                                @ViewBuilder symbol: @escaping (Value) -> some View) -> some View {
        HStack {
            Text(name)
            Spacer()
            HStack(spacing: 2) {
                ForEach(options, id: \.self) { option in
                    choice(option[keyPath: title], option, selection: selection) { selected in
                        symbol(option)
                            .frame(width: 66, height: 30)
                            .background {
                                if selected {
                                    RoundedRectangle(cornerRadius: 7)
                                        .fill(ramp.accent.opacity(0.26))
                                        .shadow(color: .black.opacity(0.13), radius: 1, y: 1)
                                }
                            }
                    }
                }
            }
            .padding(3)
            .background(.black.opacity(scheme == .dark ? 0.23 : 0.065), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    var themeChoices: some View {
        HStack {
            Text(L10n.text("Accent Color"))
            Spacer()
            HStack(spacing: 8) {
                ForEach(ThemeColor.allCases, id: \.self) { option in
                    choice(option.title, option, selection: $model.appearance.themeColor) { selected in
                        Group {
                            if option == .system {
                                Circle().fill(AngularGradient(colors: [.red, .pink, .purple, .blue, .cyan, .green,
                                                                      .yellow, .orange, .red], center: .center))
                            } else {
                                Circle().fill(LinearGradient(gradient: option.ramp(in: scheme).gradient,
                                                            startPoint: .leading, endPoint: .trailing))
                            }
                        }
                            .frame(width: 20, height: 20)
                            .overlay(Circle().strokeBorder(.primary.opacity(0.13), lineWidth: 0.6))
                            .overlay {
                                if selected {
                                    Circle().stroke(ramp.accent, lineWidth: 2).frame(width: 26, height: 26)
                                }
                            }
                            .frame(width: 30, height: 30)
                    }
                }
            }
        }
    }

    private func choice<Value: Equatable>(_ title: String, _ value: Value, selection: Binding<Value>,
                                          @ViewBuilder label: (Bool) -> some View) -> some View {
        let selected = selection.wrappedValue == value
        return Button { selection.wrappedValue = value } label: {
            label(selected).contentShape(Rectangle())
        }
            .buttonStyle(.plain)
            .help(title)
            .accessibilityLabel(title)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Static symbols share only the color ramp with the live meter.
private struct MeterStyleSymbol: View {
    let style: MixerAppearance.MeterStyle
    let ramp: ThemeColor.Ramp
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, size in
            let shell = Capsule().path(in: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1))
            let ink = GraphicsContext.Shading.linearGradient(ramp.gradient, startPoint: .zero,
                                                            endPoint: CGPoint(x: size.width, y: 0))
            context.fill(shell, with: .color(.black.opacity(scheme == .dark ? 0.35 : 0.06)))
            context.stroke(shell, with: .color(.primary.opacity(0.2)), lineWidth: 0.8)
            context.clip(to: shell)
            switch style {
            case .gradient:
                var area = Path()
                area.move(to: CGPoint(x: 0, y: 13))
                area.addCurve(to: CGPoint(x: 27, y: 10), control1: CGPoint(x: 10, y: 12), control2: CGPoint(x: 13, y: 3))
                area.addQuadCurve(to: CGPoint(x: 54, y: 8), control: CGPoint(x: 39, y: 15))
                area.addLine(to: CGPoint(x: 54, y: 20))
                area.addLine(to: CGPoint(x: 0, y: 20))
                area.closeSubpath()
                context.fill(area, with: .linearGradient(Gradient(colors: [ramp.end.opacity(0.22), ramp.start]),
                                                         startPoint: CGPoint(x: 0, y: 4), endPoint: CGPoint(x: 0, y: 18)))
            case .outline:
                context.stroke(shell, with: ink, lineWidth: 3.5)
                context.opacity = 0.2
                context.stroke(shell, with: ink, lineWidth: 8)
            case .waveform:
                var bars = Path()
                for (i, h) in [4, 7, 5, 10, 13, 8, 5, 7, 11, 8, 4, 7, 4].enumerated() {
                    bars.addRoundedRect(in: CGRect(x: 7 + 3 * i, y: 16 - h, width: 2, height: h),
                                        cornerSize: CGSize(width: 0.7, height: 0.7))
                }
                context.fill(bars, with: ink)
            case .glow:
                let glow = Gradient(colors: [ramp.start, ramp.end.opacity(0.6), ramp.end.opacity(0.08)])
                context.fill(shell, with: .radialGradient(glow, center: CGPoint(x: 26, y: 12),
                                                          startRadius: 1, endRadius: 26))
            }
        }
    }
}

private struct PanelShortcutEditor: View {
    @ObservedObject var options: StartupOptions
    @State private var error: String?

    var body: some View {
        VStack(spacing: 14) {
            Text(L10n.text("Show or Hide Mixer")).font(.headline)
            Text(L10n.text("Press a new shortcut")).font(.title3)
                .padding(.vertical, 10).frame(maxWidth: .infinity)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            Text(error ?? L10n.text("Include ⌃, ⌥ or ⌘. Press Esc to cancel."))
                .font(.callout).foregroundStyle(error == nil ? Color.secondary : Color.orange)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(L10n.text("Restore Default") + "  " + PanelKey.standard.label) { apply(.standard) }
                Spacer()
                Button(L10n.text("Cancel")) { options.recordingShortcut = false }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22).frame(width: 380)
        .background(ShortcutInput { event in
            if event.keyCode == kVK_Escape { options.recordingShortcut = false; return }
            guard let key = PanelKey(code: Int(event.keyCode), flags: event.modifierFlags) else {
                error = PanelKey.isReserved(code: Int(event.keyCode), flags: event.modifierFlags)
                    ? L10n.text("Common shortcut. Add another modifier or choose a different key.")
                    : L10n.text("Try a different key with ⌃, ⌥ or ⌘.")
                return
            }
            apply(key)
        })
    }

    private func apply(_ key: PanelKey) {
        switch options.changeShortcut(to: key) {
        case .conflict: error = L10n.text("Shortcut in use. Try another combination.")
        case .unavailable: error = L10n.text("Could not register the panel shortcut.")
        default: options.recordingShortcut = false
        }
    }
}

// Intercept key equivalents only in the recording sheet, before menu dispatch.
private struct ShortcutInput: NSViewRepresentable {
    let capture: (NSEvent) -> Void

    final class Input: NSView {
        var capture: ((NSEvent) -> Void)?
        private var monitor: Any?

        override func viewWillMove(toWindow window: NSWindow?) {
            super.viewWillMove(toWindow: window)
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard let window else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak window] event in
                guard let self, let window, event.window === window, window.isKeyWindow else { return event }
                if !event.isARepeat { capture?(event) }
                return nil
            }
        }
    }

    func makeNSView(context: Context) -> Input { Input() }
    func updateNSView(_ view: Input, context: Context) { view.capture = capture }
}
