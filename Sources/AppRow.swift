import SwiftUI
import Accessibility
import AppKit

// Keep a single menu button and focus target as the available width changes.
private struct ClassicIdentityLayout: Layout {
    let canStack: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.reduce(CGFloat(0)) { $0 + $1.sizeThatFits(.unspecified).width } + 8
        return CGSize(width: width, height: MixerAppearance.Layout.classic.controlHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let name = subviews[0], menu = subviews[1]
        let available = max(0, bounds.width - menu.sizeThatFits(.unspecified).width - 8)
        if canStack && name.sizeThatFits(.unspecified).width > available {
            name.place(at: CGPoint(x: bounds.minX, y: bounds.midY - 11), anchor: .leading,
                       proposal: ProposedViewSize(width: bounds.width, height: 21))
            menu.place(at: CGPoint(x: bounds.minX, y: bounds.midY + 10), anchor: .leading, proposal: .unspecified)
        } else {
            name.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                       proposal: ProposedViewSize(width: available, height: bounds.height))
            menu.place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: .unspecified)
        }
    }
}

private struct MeterForeground: PreferenceKey {
    static let defaultValue: [Anchor<CGRect>] = []
    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value.append(contentsOf: nextValue())
    }
}

@MainActor private struct AppLevelMeter: View {
    let model: MixerModel
    let appID: String
    let style: MixerAppearance.MeterStyle?
    @Environment(\.mixerRamp) private var ramp
    let foreground: [CGRect]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lights: MeterLights
    @State private var targets: [Float] = []
    @State private var animating = false

    init(model: MixerModel, appID: String, style: MixerAppearance.MeterStyle?, foreground: [CGRect] = []) {
        self.model = model
        self.appID = appID
        self.style = style
        self.foreground = foreground
        _lights = State(initialValue: MeterLights(style: style))
    }

    private func receive(_ values: [Float]) {
        guard values != targets else { return }
        targets = values
        if !animating {
            animating = lights.update(values, elapsed: 1.0 / 30, reduceMotion: reduceMotion)
        }
    }

    var body: some View {
        Group {
            if let style {
                CapsuleLevel(ramp: ramp, style: style, lights: lights, foreground: foreground)
                    .onReceive(model.meterBands) { readings in
                        receive(style.regions(readings[appID] ?? []))
                    }
            } else {
                let column = lights.columns[0]
                GeometryReader { geometry in
                    let height = geometry.size.height
                    Capsule().fill(.primary.opacity(0.13))
                        .overlay(alignment: .bottom) {
                            Capsule().fill(ramp.accent).frame(height: height * column.height)
                        }
                        .overlay(alignment: .bottom) {
                            if column.cap > column.height {
                                Capsule().fill(.primary.opacity(0.8)).frame(height: 1.5)
                                    .offset(y: -(height - 1.5) * column.cap)
                            }
                        }
                        .opacity(targets.isEmpty && column.cap == 0 ? 0 : 1)
                }
                .onReceive(model.meterPeaks) { readings in
                    receive(readings[appID].map { [Float(MeterScale.level($0))] } ?? [])
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: animating) {
            // Stop the display clock as soon as both the bars and caps settle.
            var previous = ContinuousClock.now
            while animating && !Task.isCancelled {
                do { try await Task.sleep(until: previous.advanced(by: .milliseconds(33)), clock: .continuous) }
                catch { return }
                let now = ContinuousClock.now
                let elapsed = previous.duration(to: now) / .seconds(1)
                previous = now
                animating = lights.update(targets, elapsed: elapsed, reduceMotion: reduceMotion)
            }
        }
    }
}

private struct AppDoubleClick: NSGestureRecognizerRepresentable {
    let open: () -> Void

    func makeNSGestureRecognizer(context: Context) -> NSClickGestureRecognizer {
        let click = NSClickGestureRecognizer()
        click.numberOfClicksRequired = 2
        click.delaysPrimaryMouseButtonEvents = false
        return click
    }

    func handleNSGestureRecognizerAction(_ recognizer: NSClickGestureRecognizer, context: Context) {
        if recognizer.state == .ended { open() }
    }
}

enum RowMoveEvent {
    case begin, update(CGFloat), drop, cancel
}

@MainActor struct AppRow: View {
    @State private var menuAnchor = PanelMenuAnchor.Reference()
    @ObservedObject var model: MixerModel
    let app: AudioApp
    let compact: Bool
    let audioStreamActive: Bool
    let keyboardSelected: Bool
    let focusedControl: FocusState<MixerPanelFocus?>.Binding
    @Binding var volumeDraft: MixerVolumeDraft?
    let dragRowsFrozen: Bool
    let onTogglePin: () -> Void
    let onEditingVolume: (Bool) -> Void
    var onMoveRow: ((RowMoveEvent) -> Void)?
    @State private var nameRange: ClosedRange<CGFloat>?
    @State private var movingRow = false
    @Environment(PanelPlacement.self) private var placement: PanelPlacement?
    @State private var opening = false
    @State private var openFailed = false
    @State private var favoriteIcon: NSImage?
    private var offline: Bool { model.isOfflineFavorite(app) }
    @State private var sliderGesture: UUID?
    @State private var sliderEditing = false
    @State private var thumbOffset: CGFloat?
    @State private var restoreVolumeValueFocus = false
    private enum ResetRequest {
        case forget, restore, ignore

        func title(_ name: String) -> String {
            switch self {
            case .forget: L10n.text("Forget saved volumes for %@?", name)
            case .restore: L10n.text("Restore defaults for %@?", name)
            case .ignore: L10n.text("Ignore %@?", name)
            }
        }

        var action: String {
            switch self {
            case .forget: L10n.text("Forget Volumes")
            case .restore: L10n.text("Restore defaults")
            case .ignore: L10n.text("Ignore")
            }
        }

        var message: String {
            switch self {
            case .forget: L10n.text("Device memory will turn off. Current volume and output will stay the same.")
            case .restore: L10n.text("This app will follow the system output, unmute at 100%, and forget its saved device volumes.")
            case .ignore: L10n.text("Original playback may resume at full volume. Your settings are kept. Restore this app in Settings → Apps.")
            }
        }
    }
    @State private var resetRequest: ResetRequest?
    @State private var issuePresented = false
    @State private var issueOpenedFromKeyboardFocus = false

    private var issueFocus: MixerPanelFocus { .row(app.id, .issue) }
    private var preference: Preference { model.preference(app) }

    @State private var pointerInside = false
    @State private var menuHovered = false
    private var hovered: Bool { pointerInside }
    private var revealActions: Bool { hovered || rowFocused }
    @State private var suppressRowClick = false
    @State private var directionLocked = false
    @State private var trackWidth: CGFloat = 0
    @State private var adjustment: CapsuleAdjustment?
    @GestureState private var dragging = false
    @Environment(\.mixerRamp) private var ramp

    private var capsule: Bool { model.appearance.layout == .capsule }
    // Keep the controls in the focus chain and reserve their hit regions when
    // visually quiet. Tab and pointer entry reveal them without resizing a row.
    private var rowFocused: Bool {
        if case let .row(id, _) = focusedControl.wrappedValue { return id == app.id }
        return false
    }

    var body: some View {
        let percent = L10n.percent(preference.volume)
        let issue = model.rowIssue(for: app)
        let state = model.rowState(for: app, issue: issue)
        let showValue = model.appearance.showPercent || revealActions || sliderEditing ||
            volumeDraft?.appID == app.id

        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                if capsule { capsuleTrack(percent) }
                HStack(spacing: capsule ? 8 : 6) {
                    if !capsule && model.liveMetersEnabled {
                        Color.clear.frame(width: 4, height: 26).overlay {
                            if app.controllable && !app.processes.isEmpty {
                                AppLevelMeter(model: model, appID: app.id, style: nil)
                                    .opacity(preference.muted ? 0.48 : 0.9)
                            }
                        }
                    }
                    if capsule {
                        muteButton(percent)
                            .anchorPreference(key: MeterForeground.self, value: .bounds) { [$0] }
                    } else {
                        appIcon.allowsHitTesting(false).background {
                            openTarget.help(L10n.text("Double-click to open %@", app.name))
                        }
                    }
                    identity(state, issue: issue)
                    if !capsule { classicSlider(percent) }
                    if issue != nil {
                        issueSlot(issue)
                            .anchorPreference(key: MeterForeground.self, value: .bounds) { [$0] }
                    }
                    volumeValue(percent)
                        .anchorPreference(key: MeterForeground.self, value: .bounds) { showValue ? [$0] : [] }
                        .opacity(showValue ? 1 : 0.001)
                        .allowsHitTesting(showValue)
                    if !capsule { muteButton(percent) }
                }
                .padding(.horizontal, capsule ? 10 : 8)
                .frame(height: model.appearance.layout.controlHeight)
                .backgroundPreferenceValue(MeterForeground.self) { anchors in
                    if capsule && model.liveMetersEnabled && app.controllable && !app.processes.isEmpty {
                        GeometryReader { proxy in
                            AppLevelMeter(model: model, appID: app.id, style: model.appearance.meterStyle,
                                          foreground: anchors.map { proxy[$0] })
                                .id(model.appearance.meterStyle)
                                .opacity(sliderEditing || volumeDraft?.appID == app.id ? 0.22 : (preference.muted ? 0.4 : 1))
                        }
                        .allowsHitTesting(false)
                    }
                }
            }
            .frame(height: model.appearance.layout.controlHeight)
            .background {
                if !capsule && (hovered || keyboardSelected) {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(keyboardSelected ? ramp.accent.opacity(0.09) : Color.primary.opacity(0.05))
                }
            }
            .contentShape(Rectangle())
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { trackWidth = $0 }
            .highPriorityGesture(rowDrag, isEnabled: capsule && app.controllable && volumeDraft?.appID != app.id)
            .onHover { pointerInside = $0 }
            if volumeDraft?.appID == app.id, volumeDraft?.invalid == true {
                Text(L10n.text("Enter a whole number from 0 to 100."))
                    .font(.caption2).foregroundStyle(.secondary)
                    .padding(.leading, 46).frame(height: 20)
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, (model.appearance.layout.rowHeight - model.appearance.layout.controlHeight) / 2)
        .onChange(of: dragging) { _, active in if !active { endDrag() } }
        .onChange(of: capsule) { _, _ in endDrag() }
        .onDisappear { endDrag() }
        .onChange(of: dragRowsFrozen) { _, frozen in
            if !frozen { endDrag() }
        }
        .onChange(of: model.needsConsent) { _, presenting in
            if presenting { endDrag() }
        }
        .onChange(of: issue != nil) { _, hasIssue in
            guard !hasIssue else { return }
            dismissIssue(issueStillExists: false)
        }
        .onChange(of: focusedControl.wrappedValue) { oldFocus, focus in
            // SwiftUI can clear focus when the button leaves its reserved slot.
            if oldFocus == issueFocus, focus == nil, model.rowIssue(for: app) == nil, !model.needsConsent {
                focusedControl.wrappedValue = issueFallbackFocus
            }
        }
        .contextMenu {
            if app.controllable { appActions }
        }
        .alert(L10n.text("Couldn’t open %@", app.name), isPresented: $openFailed) {
            Button(L10n.text("OK"), role: .cancel) {}
        } message: {
            Text(L10n.text("Make sure the app is installed and can be opened from Finder."))
        }
        .alert(resetRequest?.title(app.name) ?? "",
               isPresented: Binding(get: { resetRequest != nil }, set: { if !$0 { resetRequest = nil } }),
               presenting: resetRequest) { request in
            Button(request.action, role: .destructive) {
                guard !model.sceneChangePending, let current = model.apps.first(where: { $0.id == app.id && $0.controllable }) else { return }
                switch request {
                case .ignore: model.ignore(current)
                case .forget:
                    if model.remembersVolume(for: current) { model.toggleMemory(for: current) }
                case .restore:
                    model.reset(current)
                }
            }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: { request in
            Text(request.message)
        }
    }

    private func openApplication() {
        guard app.controllable, !opening, !sliderEditing, !suppressRowClick,
              !dragRowsFrozen, volumeDraft == nil, !model.needsConsent else { return }
        opening = true
        Task { @MainActor in
            defer { opening = false }
            if await model.openApplication(app.id) {
                placement?.closeIfTransient()
            } else {
                openFailed = true
            }
        }
    }

    private func identity(_ state: MixerRowState, issue: MixerRowIssue?) -> some View {
        let warning = state == .attention || state == .paused || state == .unavailable
        let status = offline && !warning ? L10n.text("Not running") : state.title
        // An unmanaged app may be playing through a different device of its own.
        let independentSource = !preference.customized && app.sourceDevices.count == 1 &&
            !app.sourceDevices.contains(model.defaultID) && model.devices.contains { app.sourceDevices.contains($0.id) }
        let followsSystem = preference.outputUID == nil && !independentSource
        let layout = capsule ? AnyLayout(HStackLayout(spacing: 5))
            : AnyLayout(ClassicIdentityLayout(canStack: !warning && !offline && !followsSystem))
        return layout {
            VStack(alignment: .leading, spacing: 0) {
                Text(app.name)
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(preference.muted ? Color.secondary : .primary)
                    .allowsTightening(true).minimumScaleFactor(0.9)
                if warning || offline {
                    Text(status).font(.system(size: 11, weight: .medium))
                        .foregroundStyle(warning ? Color.orange : Color.secondary).minimumScaleFactor(0.85)
                }
            }
            .lineLimit(1)
            // The row already owns the vertical hit area. Scrolling only changes its y position.
            .onGeometryChange(for: ClosedRange<CGFloat>.self) {
                let frame = $0.frame(in: .global)
                return (frame.minX - 3)...(frame.maxX + 3)
            } action: { nameRange = $0 }
            .help(app.name + " · " + status)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(audioStreamActive ? L10n.text("%@, audio stream active", app.name) : app.name)
            .accessibilityValue([status, model.isPinned(app) ? L10n.text("Favorite") : nil].compactMap { $0 }.joined(separator: ", "))
            .allowsHitTesting(false)
            .anchorPreference(key: MeterForeground.self, value: .bounds) { [$0] }

            // Reserve the trailing controls even at rest so revealing them never
            // moves the name, track, or percentage.
            if capsule {
                Spacer(minLength: 0)
            }
            outputMenu(issue: issue, followsSystem: followsSystem, warning: warning || offline)
                .anchorPreference(key: MeterForeground.self, value: .bounds) { followsSystem && !revealActions ? [] : [$0] }
                .fixedSize()
                .layoutPriority(1)
        }
        .frame(width: capsule ? nil : (compact ? 196 : 224) - (model.liveMetersEnabled ? 10 : 0), alignment: .leading)
        .frame(maxWidth: capsule ? .infinity : nil, alignment: .leading)
        .background {
            openTarget
                .simultaneousGesture(rowDrag, isEnabled: !capsule && onMoveRow != nil)
                .help(onMoveRow == nil ? L10n.text("Double-click to open %@", app.name)
                      : L10n.text("Double-click to open %@. Drag the name up or down to reorder.", app.name))
        }
    }

    @ViewBuilder private var openTarget: some View {
        if app.controllable {
            Color.clear.contentShape(Rectangle())
                .gesture(AppDoubleClick(open: openApplication))
                .accessibilityHidden(true)
        }
    }

    private func muteButton(_ percent: String) -> some View {
        Button { if !suppressRowClick { model.toggleMute(for: app) } } label: {
            if capsule {
                appIcon.opacity(preference.muted ? 0.5 : 1)
                    .overlay(alignment: .bottomTrailing) {
                        if preference.muted && (revealActions || !model.appearance.showPercent || sliderEditing) {
                            Image(systemName: "speaker.slash.fill")
                                .font(.system(size: 9)).padding(3)
                                .background(.regularMaterial, in: Circle())
                        }
                    }
                    .frame(width: 32, height: 38).contentShape(Rectangle())
            } else {
                Image(systemName: preference.muted ? "speaker.slash.fill" :
                      (preference.volume == 0 ? "speaker.fill" : "speaker.wave.2.fill"))
                    .font(.system(size: 16)).foregroundStyle(hovered ? Color.primary : Color.secondary).frame(width: 28, height: 28).contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .focused(focusedControl, equals: .row(app.id, .mute))
        .disabled(!app.controllable)
        .accessibilityLabel(preference.muted ? L10n.text("Unmute %@", app.name) : L10n.text("Mute %@", app.name))
        .help(preference.muted ? L10n.text("Unmute and restore %@", percent) : L10n.text("Mute"))
    }

    private func classicSlider(_ percent: String) -> some View {
        let focus = MixerPanelFocus.row(app.id, .volume)
        return volumeControl(percent, focus: focus) {
            GeometryReader { geometry in
                ClassicRail(fraction: CGFloat(preference.volume / 100), muted: preference.muted,
                            focused: focusedControl.wrappedValue == focus)
                    .contentShape(Rectangle())
                    .gesture(classicDrag(width: geometry.size.width))
            }
            .frame(minWidth: 106, maxWidth: .infinity, minHeight: 28, maxHeight: 28)
        }
    }

    private func classicDrag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($dragging) { _, active, _ in active = true }
            .onChanged { event in
                let travel = width - ClassicRail.diameter
                let radius = ClassicRail.diameter / 2
                guard travel > 0, app.controllable, !model.needsConsent, !model.sceneChangePending else { return }
                if thumbOffset == nil {
                    // Grabbing the edge of the thumb must not change volume on press.
                    let offset = event.startLocation.x - (radius + travel * preference.volume / 100)
                    thumbOffset = abs(offset) <= radius ? offset : 0
                    focusedControl.wrappedValue = .row(app.id, .volume)
                    sliderEditingChanged(true)
                }
                guard let thumbOffset, sliderGesture != nil else { return }
                let value = (event.location.x - radius - thumbOffset) * 100 / travel
                let volume = min(100, max(0, value.rounded()))
                if volume != preference.volume { updateSliderVolume(volume) }
            }
            .onEnded { _ in endDrag() }
    }

    // Lock direction once. Global coordinates stay stable while the row follows the pointer.
    private var rowDrag: some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .global)
            .updating($dragging) { _, active, _ in active = true }
            .onChanged { event in
                suppressRowClick = true
                guard app.controllable, !model.needsConsent, !model.sceneChangePending else { return }
                if !directionLocked {
                    directionLocked = true
                    if abs(event.translation.height) > abs(event.translation.width) {
                        if let onMoveRow, nameRange?.contains(event.startLocation.x) == true {
                            movingRow = true
                            onMoveRow(.begin)
                        }
                    } else if capsule && trackWidth > 0 {
                        sliderEditingChanged(true)
                        guard sliderGesture != nil else { endDrag(); return }
                        adjustment = CapsuleAdjustment(volume: preference.volume)
                    }
                }
                if movingRow {
                    onMoveRow?(.update(event.translation.height))
                } else if let value = adjustment?.move(to: event.translation.width, width: trackWidth) {
                    updateSliderVolume(value)
                }
            }
            .onEnded { _ in
                if movingRow {
                    movingRow = false
                    onMoveRow?(.drop)
                }
                endDrag()
            }
    }

    private func capsuleTrack(_ percent: String) -> some View {
        let focus = MixerPanelFocus.row(app.id, .volume)
        return volumeControl(percent, focus: focus) {
            CapsuleRail(fraction: CGFloat(preference.volume / 100), muted: preference.muted,
                        hovered: hovered || sliderEditing, selected: focusedControl.wrappedValue == focus || keyboardSelected)
                .contentShape(Capsule())
        }
    }

    private func volumeControl(_ percent: String, focus: MixerPanelFocus,
                               @ViewBuilder content: () -> some View) -> some View {
        content()
            .focusable(app.controllable)
            .focused(focusedControl, equals: focus)
            .focusEffectDisabled()
            .onKeyPress(keys: [.leftArrow, .rightArrow]) { key in
                stepVolume(key.key == .rightArrow ? 1 : -1)
                return .handled
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L10n.text("Volume for %@", app.name))
            .accessibilityValue(preference.muted ? L10n.text("%@ when unmuted", percent) : percent)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: stepVolume(1)
                case .decrement: stepVolume(-1)
                @unknown default: break
                }
            }
            .disabled(!app.controllable)
    }

    private func stepVolume(_ delta: Double) {
        guard !sliderEditing else { return }
        updateSliderVolume(max(0, min(100, preference.volume + delta)))
    }

    private func endDrag() {
        // A borderless button may fire on the same mouse-up that ends a drag.
        if suppressRowClick { DispatchQueue.main.async { suppressRowClick = false } }
        if movingRow {
            movingRow = false
            onMoveRow?(.cancel)
        }
        directionLocked = false
        adjustment = nil
        thumbOffset = nil
        sliderEditingChanged(false)
    }

    private func sliderEditingChanged(_ editing: Bool) {
        guard editing != sliderEditing else { return }
        guard !editing || !model.needsConsent else { return }
        sliderEditing = editing
        if editing {
            onEditingVolume(true)
            sliderGesture = model.beginVolumeGesture(for: app)
        } else {
            if let gesture = sliderGesture { model.endVolumeGesture(gesture) }
            sliderGesture = nil
            onEditingVolume(false)
        }
    }

    private func updateSliderVolume(_ value: Double) {
        guard !model.needsConsent else { return }
        if sliderEditing {
            guard let gesture = sliderGesture else { return }
            model.setVolume(for: app, to: value, gesture: gesture)
        } else {
            model.setVolume(for: app, to: value)
        }
    }

    private var appIcon: some View {
        Group {
            if let url = app.url {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
            } else if let favoriteIcon {
                Image(nsImage: favoriteIcon).resizable()
            } else {
                Image(systemName: "app").resizable()
            }
        }
        .task(id: app.url == nil && model.isPinned(app) ? app.id : nil) {
            guard app.url == nil, model.isPinned(app),
                  let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.id) else {
                favoriteIcon = nil
                return
            }
            favoriteIcon = NSWorkspace.shared.icon(forFile: url.path)
        }
        .opacity(offline ? 0.64 : 1)
        .frame(width: 32, height: 32)
        .overlay(alignment: .topLeading) {
            if model.isPinned(app) {
                Image(systemName: "star.fill")
                    .font(.system(size: 7, weight: .medium))
                    .foregroundStyle(ramp.accent)
                    .frame(width: 11, height: 11)
                    .background(.regularMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(.primary.opacity(0.14), lineWidth: 0.5))
                    .offset(x: -2, y: -2)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if audioStreamActive && !preference.muted && !model.liveMetersEnabled {
                Image(systemName: "waveform")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 13, height: 13)
                    .background(Color(nsColor: .windowBackgroundColor), in: Circle())
                    .overlay(Circle().strokeBorder(.primary.opacity(0.25), lineWidth: 1))
                    .help(L10n.text("Audio stream active: the app’s audio process reports output activity."))
            }
        }
        .accessibilityHidden(true)
    }

    private var volumeValueFocus: MixerPanelFocus { .row(app.id, .volumeValue) }
    private var volumeFieldFocus: MixerPanelFocus { .row(app.id, .volumeField) }
    private var volumeEntryHint: String { L10n.text("Enter a whole number from 0 to 100, then press Return to apply or Escape to cancel.") }

    @ViewBuilder private func volumeValue(_ percent: String) -> some View {
        Group {
            if !app.controllable {
                Text(percent)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(L10n.text("Volume for %@", app.name))
                    .accessibilityValue(percent)
            } else if volumeDraft?.appID == app.id {
                TextField("", text: Binding(get: { volumeDraft?.text ?? "" }, set: { text in
                    guard volumeDraft?.appID == app.id else { return }
                    volumeDraft?.text = text
                    volumeDraft?.invalid = false
                }))
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .focused(focusedControl, equals: volumeFieldFocus)
                .onAppear {
                    guard let draft = volumeDraft, draft.appID == app.id else { return }
                    let focus = focusedControl.wrappedValue
                    if focus == nil || focus == draft.openingFocus || focus == volumeValueFocus {
                        focusedControl.wrappedValue = volumeFieldFocus
                    } else if focus != volumeFieldFocus {
                        volumeDraft = nil
                    }
                }
                .onSubmit { commitVolumeDraft() }
                .onExitCommand { discardVolumeDraft() }
                .accessibilityLabel(L10n.text("Volume percentage for %@", app.name))
                .accessibilityHint(volumeEntryHint)
                .help(volumeEntryHint)
            } else {
                Button {
                    guard !suppressRowClick else { return }
                    let current = Int(preference.volume.rounded())
                    volumeDraft = MixerVolumeDraft(appID: app.id, openingFocus: focusedControl.wrappedValue,
                                                   text: current.formatted(.number.grouping(.never)))
                } label: {
                    Group {
                        if capsule && preference.muted && !revealActions && !sliderEditing {
                            Image(systemName: "speaker.slash.fill").font(.system(size: 17))
                        } else { Text(percent) }
                    }
                        .foregroundStyle(capsule || hovered ? Color.primary : Color.secondary)
                        .frame(maxWidth: .infinity, minHeight: 26, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .focused(focusedControl, equals: volumeValueFocus)
                .onAppear {
                    guard restoreVolumeValueFocus else { return }
                    restoreVolumeValueFocus = false
                    if !model.needsConsent, focusedControl.wrappedValue == nil || focusedControl.wrappedValue == volumeFieldFocus {
                        focusedControl.wrappedValue = volumeValueFocus
                    }
                }
                .accessibilityLabel(L10n.text("Edit volume for %@", app.name))
                .accessibilityValue(preference.muted ? L10n.text("%@ when unmuted", percent) : percent)
                .help(L10n.text("Edit volume for %@", app.name))
            }
        }
        .font(.system(size: 15, weight: .regular))
        .monospacedDigit()
        .lineLimit(1)
        .frame(width: capsule ? 52 : 47, height: 30, alignment: .trailing)
    }

    private func commitVolumeDraft() {
        guard let draft = volumeDraft, draft.appID == app.id,
              focusedControl.wrappedValue == volumeFieldFocus else { return }
        guard let value = parseVolumePercent(draft.text, locale: .current) else {
            volumeDraft?.invalid = true
            AccessibilityNotification.Announcement(L10n.text("Enter a whole number from 0 to 100.")).post()
            return
        }
        discardVolumeDraft()
        model.setVolume(for: app, to: Double(value))
    }

    private func discardVolumeDraft() {
        guard volumeDraft?.appID == app.id, focusedControl.wrappedValue == volumeFieldFocus else { return }
        restoreVolumeValueFocus = true
        volumeDraft = nil
    }

    private var pinMenuItem: some View {
        Button(model.isPinned(app) ? L10n.text("Remove from Favorites") : L10n.text("Add to Favorites"), action: onTogglePin)
            .accessibilityLabel(model.isPinned(app) ? L10n.text("Remove %@ from Favorites", app.name) : L10n.text("Add %@ to Favorites", app.name))
            .disabled(!app.controllable)
    }

    @ViewBuilder private func issueSlot(_ issue: MixerRowIssue?) -> some View {
        ZStack {
            if let issue {
                let summary = issueSummary(issue)
                let informational = isInformational(issue)
                Button {
                    issueOpenedFromKeyboardFocus = focusedControl.wrappedValue == issueFocus
                    issuePresented = true
                } label: {
                    Image(systemName: informational ? "info.circle" : "exclamationmark.circle")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(informational ? Color.secondary : Color.orange)
                        .frame(width: 24, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .focused(focusedControl, equals: issueFocus)
                .accessibilityLabel(L10n.text("Show details for %1$@: %2$@", app.name, summary))
                .help(summary)
            } else {
                Color.clear
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: 24, height: 26)
        .popover(isPresented: issuePresentation, attachmentAnchor: .rect(.bounds), arrowEdge: .trailing) {
            if let issue {
                MixerIssuePopover(title: issueSummary(issue), context: app.name + " · " + outputLabel, detail: issueDetail(issue),
                                  guidance: issueGuidance(issue), summary: warningSummary(issue),
                                  recovery: recoveryMenu(issue), retry: retryAction(for: issue)) {
                    dismissIssue(issueStillExists: model.rowIssue(for: app) != nil)
                }
            }
        }
    }

    private var issuePresentation: Binding<Bool> {
        Binding(get: { issuePresented }, set: { presented in
            if presented {
                issuePresented = true
            } else if issuePresented {
                dismissIssue(issueStillExists: model.rowIssue(for: app) != nil)
            }
        })
    }

    private var issueFallbackFocus: MixerPanelFocus {
        model.apps.contains(where: { $0.id == app.id && $0.controllable }) ? .row(app.id, .output) : .actions
    }

    private func dismissIssue(issueStillExists: Bool) {
        let focus = focusedControl.wrappedValue
        let hadIssueFocus = focus == issueFocus || (issuePresented && focus == nil && issueOpenedFromKeyboardFocus)
        issuePresented = false
        issueOpenedFromKeyboardFocus = false
        if hadIssueFocus, !model.needsConsent {
            let rowStillExists = model.apps.contains { $0.id == app.id }
            focusedControl.wrappedValue = issueStillExists && rowStillExists ? issueFocus : issueFallbackFocus
        }
    }

    private func issueSummary(_ issue: MixerRowIssue) -> String {
        switch issue {
        case .outputUnavailable: L10n.text("Output unavailable")
        case .routingFailed: L10n.text("Audio routing failed")
        case .safetyWarning: L10n.text("Audio safety warning")
        case .status: L10n.text("Audio routing status")
        }
    }

    private func isInformational(_ issue: MixerRowIssue) -> Bool {
        if case .status = issue { return true }
        return false
    }

    private func warningSummary(_ issue: MixerRowIssue) -> String? {
        // Never collapse a safety detail unless its evidence provides an equally
        // explicit warning about possible original playback or requested mute.
        guard case .safetyWarning = issue, let notice = model.routeNotice(for: app),
              case .failure = notice.display else { return nil }
        let explanation: String?
        if let failure = notice.failure, failure.retryPending {
            explanation = L10n.text("Reconnecting audio…")
        } else if let failure = notice.failure, failure.stage == .outputStart || failure.stage == .layout {
            switch failure.code {
            case RouteFailureInfo.isolationCode:
                explanation = L10n.text("Could not isolate app audio from the microphone")
            case -1, -2, -3, -4, -30:
                explanation = L10n.text("The current audio configuration is unsupported.")
            default:
                explanation = L10n.text("Audio connection failed. Check the output and retry.")
            }
        } else {
            explanation = nil
        }
        let warning: String
        switch notice.safetyEvidence {
        case .sourceMuteRequested:
            warning = L10n.text("Processing paused. Original audio was requested to mute, but silence is not confirmed.")
        case .originalPlaybackMayContinue:
            warning = L10n.text("Changes were not applied. Original audio may still play at full volume.")
        case nil: return nil
        }
        return [explanation, warning].compactMap { $0 }.joined(separator: " ")
    }

    private func issueGuidance(_ issue: MixerRowIssue) -> String? {
        guard case .outputUnavailable = issue else { return nil }
        return L10n.text("Check the device or choose an output from this app’s output menu.")
    }

    private func canRetryIssue(_ issue: MixerRowIssue) -> Bool {
        switch issue {
        case .routingFailed, .safetyWarning:
            app.controllable && model.canRetryCurrentRowIssue
        case .outputUnavailable, .status:
            false
        }
    }

    private func retryAction(for issue: MixerRowIssue) -> (() -> Void)? {
        guard canRetryIssue(issue) else { return nil }
        return {
            guard model.apps.contains(where: { $0.id == app.id && $0.controllable }),
                  model.rowIssue(for: app) == issue, canRetryIssue(issue) else { return }
            model.retry(appID: app.id)
            dismissIssue(issueStillExists: model.rowIssue(for: app) != nil)
        }
    }

    private func issueDetail(_ issue: MixerRowIssue) -> String {
        switch issue {
        case .outputUnavailable:
            if model.routeNotice(for: app)?.display == .missingOutputHeld {
                return L10n.text("%@ is not in MixGlide’s current output list. MixGlide requested source mute.", outputLabel)
            }
            return L10n.text("%@ is not in MixGlide’s current output list.", outputLabel)
        case let .routingFailed(detail), let .safetyWarning(detail), let .status(detail):
            return detail
        }
    }

    @ViewBuilder private func outputChoices(_ select: @escaping (OutputDevice?) -> Void) -> some View {
        let systemName = model.devices.first { $0.id == model.defaultID }?.menuName(in: model.devices)
        let followTitle = L10n.text("Follow System")
        Button { select(nil) } label: {
            if preference.outputUID == nil {
                Label(followTitle, systemImage: "checkmark")
            } else {
                Text(followTitle)
            }
        }
        .accessibilityValue(systemName ?? "")
        .accessibilityAddTraits(preference.outputUID == nil ? .isSelected : [])
        ForEach(model.devices) { device in
            let name = device.menuName(in: model.devices)
            let title = device.profile.reason.map { L10n.text("%1$@ · %2$@", name, $0) } ?? name
            Button { select(device) } label: {
                if preference.outputUID == device.uid {
                    Label(title, systemImage: "checkmark")
                } else {
                    if let saved = model.rememberedVolume(for: app, on: device), saved < preference.volume {
                        Text(L10n.text("%1$@ · %2$@", name, L10n.percent(saved)))
                    } else { Text(title) }
                }
            }
            .accessibilityAddTraits(preference.outputUID == device.uid ? .isSelected : [])
            .disabled(!device.profile.allowsRouting)
            .help(title)
        }
    }

    private func recoveryMenu(_ issue: MixerRowIssue) -> AnyView? {
        guard app.controllable, issue == .outputUnavailable || model.isSelectedOutputUnavailable(for: app) else { return nil }
        return AnyView(Menu(L10n.text("Choose Another Output")) {
            outputChoices { device in
                guard model.apps.contains(where: { $0.id == app.id && $0.controllable }),
                      model.rowIssue(for: app) == issue else { return }
                model.selectOutput(device, for: app)
                dismissIssue(issueStillExists: model.rowIssue(for: app) != nil)
            }
        }.disabled(model.sceneChangePending))
    }

    // Both entry points use the same actions, availability and confirmation rules.
    @ViewBuilder private var appActions: some View {
        pinMenuItem
        Button(L10n.text("Open %@", app.name), action: openApplication)
            .disabled(opening || volumeDraft != nil)
        Divider()
        if model.isSelectedOutputUnavailable(for: app) {
            Text(L10n.text("%@ · unavailable", outputLabel))
        }
        outputChoices { model.selectOutput($0, for: app) }
            .disabled(model.sceneChangePending)
        Divider()
        if let option = model.recallOption(for: app) {
            Button(L10n.text("Use %1$@ on %2$@", L10n.percent(option.volume), option.device.menuName(in: model.devices))) {
                model.recall(option.device, volume: option.volume, for: app)
            }
        }
        Toggle(L10n.text("Remember Volume by Device"), isOn: Binding(
            get: { model.remembersVolume(for: app) },
            set: { enabled in
                guard enabled != model.remembersVolume(for: app) else { return }
                if enabled { model.toggleMemory(for: app) } else { resetRequest = .forget }
            }
        ))
        .disabled(model.sceneChangePending)
        Divider()
        Button(L10n.text("Reset Volume")) { model.resetVolume(app) }
            .disabled(model.sceneChangePending || (preference.volume == 100 && !preference.muted))
        // Without a route or memory the full reset is identical to a volume reset.
        if preference.outputUID != nil || model.remembersVolume(for: app) {
            Button(L10n.text("Restore App Defaults…")) { resetRequest = .restore }
                .disabled(model.sceneChangePending)
        }
        Divider()
        Button(L10n.text("Ignore This App…")) { resetRequest = .ignore }
            .disabled(model.sceneChangePending)
    }

    private func outputMenu(issue: MixerRowIssue?, followsSystem: Bool, warning: Bool) -> some View {
        let output = outputLabel
        let systemName = model.devices.first { $0.id == model.defaultID }?.menuName(in: model.devices)
        let missing = model.isSelectedOutputUnavailable(for: app)
        let title = missing ? L10n.text("Unavailable") : shortOutputTitle(output)
        let accessibilityOutput = missing ? L10n.text("%@ · unavailable", output) : output
        let notice = model.routeNotice(for: app)
        let safetyMessage = notice?.safetyMessage
        let status = safetyMessage ?? issue.map(issueSummary) ?? notice?.message ?? L10n.text("Checking…")
        let explanation: String
        if followsSystem && systemName != nil {
            explanation = L10n.text("Following System: %1$@\n%2$@", systemName ?? output, status)
        } else if !preference.customized {
            explanation = L10n.text("Output: %1$@\n%2$@", accessibilityOutput, status)
        } else if preference.outputUID == nil {
            explanation = L10n.text("Following System: %1$@\n%2$@", accessibilityOutput, status)
        } else if case .outputUnavailable = issue, safetyMessage == nil {
            explanation = L10n.text("Selected Output: %@", accessibilityOutput)
        } else {
            explanation = L10n.text("Selected Output: %1$@\n%2$@", accessibilityOutput, status)
        }

        // A Menu can start tracking on mouse-down, before the row knows
        // whether the pointer is about to drag. Wait for a completed click.
        return Button {
            guard !suppressRowClick else { return }
            menuAnchor.present(appActions)
        } label: {
            Group {
                if followsSystem {
                    Image(systemName: "ellipsis")
                        .frame(width: 24, height: 24)
                        .opacity(revealActions ? (menuHovered ? 1 : 0.72) : 0)
                } else {
                    outputBadge(title, missing: missing, warning: warning)
                }
            }
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsWindowActivationEvents(true)
        .focused(focusedControl, equals: .row(app.id, .output))
        .background { PanelMenuAnchor(reference: menuAnchor).allowsHitTesting(false) }
        .disabled(!app.controllable)
        // The row already supplies hover feedback. Keep the device pill as the only surface here.
        .onHover { menuHovered = $0 }
        .accessibilityLabel(L10n.text("Actions and output for %@", app.name))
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

    private func outputBadge(_ title: String, missing: Bool, warning: Bool) -> some View {
        let tint: Color = missing ? .orange : ramp.accent
        let reveal = revealActions && app.controllable
        // Reserve the same hit target at rest. Only the pill background extends
        // around the menu glyph, keeping the text and neighbouring controls still.
        let indicator: CGFloat = 15
        return Text(title)
            .font(.system(size: 11, weight: .medium))
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(minWidth: 42, maxWidth: capsule ? 108 : (warning ? 82 : 144))
            .padding(.horizontal, 8)
            .padding(.trailing, indicator)
            .frame(height: 20)
            .overlay(alignment: .trailing) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .padding(.trailing, 7)
                    .opacity(reveal ? 1 : 0)
            }
            .foregroundStyle(missing ? Color.orange : Color.primary)
            .background {
                Capsule().fill(tint.opacity(menuHovered ? 0.20 : 0.12))
                    .padding(.trailing, reveal ? 0 : indicator)
            }
    }

    private func shortOutputTitle(_ name: String) -> String {
        let suffix = [" 扬声器", "扬声器", " Speakers"].first { name.hasSuffix($0) && name.count > $0.count }
        return suffix.map { String(name.dropLast($0.count)) } ?? name
    }
}

private struct MixerIssuePopover: View {
    let title: String
    let context: String?
    let detail: String
    let guidance: String?
    let summary: String?
    let recovery: AnyView?
    let retry: (() -> Void)?
    let close: () -> Void
    @State private var expanded = false
    @FocusState private var closeFocused: Bool

    init(title: String, context: String? = nil, detail: String, guidance: String? = nil,
         summary: String? = nil, recovery: AnyView? = nil, retry: (() -> Void)? = nil,
         close: @escaping () -> Void) {
        self.title = title
        self.context = context
        self.detail = detail
        self.guidance = guidance
        self.summary = summary
        self.recovery = recovery
        self.retry = retry
        self.close = close
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                if let context {
                    Text(context).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(2).truncationMode(.middle).help(context)
                }
            }
            ViewThatFits(in: .vertical) {
                message.fixedSize(horizontal: false, vertical: true)
                ScrollView { message }
            }
            .font(.callout)
            .frame(maxHeight: 180)
            HStack {
                Spacer()
                Button(L10n.text("Close"), action: close)
                    .keyboardShortcut(.cancelAction)
                    .mixerHover()
                    .focused($closeFocused)
                if let retry {
                    Button(L10n.text("Retry This App"), action: retry)
                        .mixerHover()
                }
            }
        }
        .padding(16)
        .frame(width: 300)
        .defaultFocus($closeFocused, true)
    }

    private var message: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let summary { Text(summary).textSelection(.enabled) }
            else { Text(detail).textSelection(.enabled) }
            if let guidance { Text(guidance) }
            if let recovery { recovery }
            if summary != nil {
                DisclosureGroup(L10n.text("Technical Details"), isExpanded: $expanded) {
                    Text(detail).font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension RouteNotice {
    var safetyMessage: String? {
        if safetyEvidence != nil { return message }
        if case .safetyDetail = display { return message }
        return nil
    }
}
