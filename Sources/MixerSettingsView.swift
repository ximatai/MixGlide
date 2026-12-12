import SwiftUI
import ServiceManagement

@MainActor struct MixerSettingsView: View {
    @ObservedObject var model: MixerModel
    @ObservedObject var options: StartupOptions
    let copyDiagnostics: () -> Bool
    @State private var copied: Bool?

    @State private var page = 0

    #if PRODUCTION_PANEL
    func previewIgnoredApps() -> Self {
        var view = self
        view._page = State(initialValue: 3)
        return view
    }
    #endif

    var body: some View {
        VStack(spacing: 0) {
            Picker(L10n.text("Settings…"), selection: $page) {
                Text(L10n.text("Appearance")).tag(0)
                Text(L10n.text("General")).tag(1)
                Text(L10n.text("Ignored Apps")).tag(3)
                Text(L10n.text("Diagnostics")).tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 22).padding(.top, 18)
            Form {
                if page == 0 { appearanceControls }
                else if page == 1 { startupControls }
                else if page == 3 { ignoredControls }
                else { diagnostics }
            }
            .formStyle(.grouped)
            .toggleStyle(.switch)
        }
        .frame(width: 500, height: 445)
        .background(Color(nsColor: .windowBackgroundColor))
        .preferredColorScheme(model.appearance.palette.scheme)
    }

    @ViewBuilder private var ignoredControls: some View {
        Section {
            if model.ignoredApps.isEmpty {
                Text(L10n.text("No ignored apps. Choose Ignore This App from an app’s … menu."))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(model.ignoredApps.keys.sorted(), id: \.self) { id in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.ignoredApps[id] ?? id).lineLimit(1)
                            Text(id).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button(L10n.text("Restore")) { model.restoreIgnoredApp(id) }
                            .disabled(model.sceneChangePending)
                            .accessibilityLabel(L10n.text("Restore %@", model.ignoredApps[id] ?? id))
                    }
                }
            }
        } footer: {
            if !model.ignoredApps.isEmpty {
                Text(L10n.text("Restoring an app reapplies its saved volume and output."))
            }
        }
    }

    @ViewBuilder private var appearanceControls: some View {
        Section(L10n.text("Panel Layout")) {
            HStack(spacing: 18) {
                layoutOption(.classic, L10n.text("Classic"))
                layoutOption(.capsule, L10n.text("Capsule"))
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
            Toggle(L10n.text("Live Levels"), isOn: Binding(
                get: { model.liveMetersEnabled },
                set: { if $0 != model.liveMetersEnabled { model.toggleLiveMeters() } }
            ))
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
                        Image(systemName: "headphones")
                        Text(verbatim: "AirPods Pro").fontWeight(.medium)
                        Spacer()
                    }
                    .font(.system(size: 10))
                    .padding(.horizontal, 6)
                    Divider()
                    ForEach([65, 38, 82], id: \.self) { volume in
                        HStack(spacing: 6) {
                            Image(systemName: volume == 65 ? "safari.fill" : volume == 38 ? "music.note" : "message.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 16, height: 16)
                                .background(volume == 65 ? Color.blue : volume == 38 ? .pink : .green,
                                            in: RoundedRectangle(cornerRadius: 4))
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
                            } else { Spacer() }
                            Text(L10n.percent(Double(volume))).font(.system(size: 9).monospacedDigit())
                        }
                        .padding(.horizontal, 7).frame(height: 22)
                        .background {
                            if layout == .capsule {
                                CapsuleRail(fraction: CGFloat(volume) / 100, muted: false, hovered: false, selected: false)
                            }
                        }
                    }
                }
                .padding(.horizontal, 17).padding(.vertical, 13)
                .background { MixerSurface().clipShape(RoundedRectangle(cornerRadius: 12)) }
                .shadow(color: .black.opacity(0.07), radius: 4, y: 2)
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? Color.accentColor : .secondary.opacity(0.25), lineWidth: selected ? 2 : 1))
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                            .background(.background, in: Circle()).padding(5)
                    }
                }
                Text(title).fontWeight(selected ? .semibold : .regular)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var startupControls: some View {
        Section(L10n.text("Startup and Shortcuts")) {
            Toggle(L10n.text("Launch at Login"), isOn: Binding(
                get: { options.login == .enabled || options.login == .approvalRequired },
                set: options.setLogin
            ))
            .disabled(!options.canManageLogin || options.login == .unavailable)
            loginGuidance

            Toggle(isOn: Binding(get: { options.shortcutRequested }, set: options.setShortcut)) {
                HStack {
                    Text(L10n.text("Show or Hide Mixer"))
                    Spacer()
                    Text(PanelShortcut.label).monospaced().foregroundStyle(.secondary)
                }
            }
            if options.shortcutRequested && options.shortcut != .registered {
                HStack {
                    Text(options.shortcut == .conflict
                         ? L10n.text("The panel shortcut is already registered by another app.")
                         : L10n.text("Could not register the panel shortcut."))
                    Spacer()
                    Button(L10n.text("Retry")) { options.setShortcut(true) }
                }
            }
        }
    }

    private var diagnostics: some View {
        Section(L10n.text("Diagnostics")) {
            if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
               let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                Text(verbatim: "AppMixer \(version) (\(build))").font(.callout.monospacedDigit())
            }
            Text(L10n.text("Copies version, processing status and route counts. No app names, device names or audio are included."))
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button(L10n.text("Copy Diagnostics")) { copied = copyDiagnostics() }
                if let copied {
                    Text(copied ? L10n.text("Copied") : L10n.text("Copy failed"))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var loginGuidance: some View {
        if !options.canManageLogin {
            Text(L10n.text("Move AppMixer to Applications to manage launch at login."))
                .font(.callout).foregroundStyle(.secondary)
        } else if options.login == .approvalRequired {
            Text(L10n.text("Launch at login needs approval in System Settings."))
        } else if options.login == .unavailable {
            Text(L10n.text("The login item is unavailable for this copy of AppMixer."))
        }
        if options.loginChangeFailed { Text(L10n.text("Could not change launch at login.")) }
        if options.login == .approvalRequired || options.loginChangeFailed ||
            (options.canManageLogin && options.login == .unavailable) {
            Button(L10n.text("Open Login Items Settings")) { SMAppService.openSystemSettingsLoginItems() }
        }
    }
}
