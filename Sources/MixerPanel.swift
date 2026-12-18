import SwiftUI
import Accessibility
import AppKit

enum MixerRowControl: Hashable {
    case volume, volumeValue, volumeField, mute, output, issue
}

enum MixerPanelFocus: Hashable {
    case navigation, actions
    case row(AudioApp.ID, MixerRowControl)
}

struct MixerVolumeKeySequence {
    private var target: (appID: AudioApp.ID, key: Character)?

    mutating func accepts(appID: AudioApp.ID, key: Character, isRepeat: Bool) -> Bool {
        if isRepeat { return target?.appID == appID && target?.key == key }
        target = (appID, key)
        return true
    }

    func owns(key: Character) -> Bool { target?.key == key }
    func owns(appID: AudioApp.ID?) -> Bool { target?.appID == appID }
    mutating func reset() { target = nil }
}

struct MixerVolumeDraft {
    let appID: AudioApp.ID
    let openingFocus: MixerPanelFocus?
    var text: String
    var invalid = false
}

// Anchor a native menu to the button even when invoked from the keyboard.
struct PanelMenuAnchor: NSViewRepresentable {
    @MainActor final class Reference {
        weak var view: NSView?

        func present<Content: View>(_ actions: Content) {
            guard let view, view.window?.isVisible == true else { return }
            let menu = NSHostingMenu(rootView: actions)
            let bottom = view.isFlipped ? view.bounds.maxY : view.bounds.minY
            menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.minX, y: bottom), in: view)
        }
    }

    let reference: Reference
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        reference.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}

// Let one AppKit control handle activation, mouse-down and menu tracking.
private final class HeaderPullDown: NSPopUpButton {
    // The transparent pull-down has no bezel extending beyond its SwiftUI frame.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var refreshActions: (() -> Void)?
    @objc func prepareMenu(_ notification: Notification) { refreshActions?() }
}

private struct HeaderMenuButton<Actions: View>: NSViewRepresentable {
    let actions: Actions

    // Ignore the hidden menu title's intrinsic width so it cannot cover mute.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: HeaderPullDown, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 28, height: 28))
    }

    func makeNSView(context: Context) -> HeaderPullDown {
        let button = HeaderPullDown(frame: .zero, pullsDown: true)
        button.isBordered = false
        button.isTransparent = true
        (button.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        button.menu = makeMenu()
        NotificationCenter.default.addObserver(button, selector: #selector(HeaderPullDown.prepareMenu(_:)),
                                               name: NSPopUpButton.willPopUpNotification, object: button)
        return button
    }

    private func makeMenu() -> NSMenu {
        // AppKit reserves and hides the first pull-down item as the title.
        NSHostingMenu(rootView: Group {
            Button(L10n.text("MixGlide Actions")) {}.disabled(true)
            actions
        })
    }

    func updateNSView(_ button: HeaderPullDown, context: Context) {
        // Snapshot the latest actions on opening, leaving a tracking menu alone.
        button.refreshActions = { [weak button] in
            button?.menu = makeMenu()
        }
    }
}

/// Keep the source row mounted during the drag. Only its neighbors move into the gap.
private struct RowMove {
    let rows: [AudioApp]
    let source: Int
    let indices: [String: Int]
    let range: ClosedRange<Int>
    let height: CGFloat
    let initialScroll: CGFloat
    var translation: CGFloat = 0
    var id: String { rows[source].id }

    func displacement(scroll: CGFloat) -> CGFloat {
        min(CGFloat(range.upperBound - source) * height,
            max(CGFloat(range.lowerBound - source) * height, translation + scroll - initialScroll))
    }

    func destination(scroll: CGFloat) -> Int {
        source + Int((displacement(scroll: scroll) / height).rounded())
    }

    // At the viewport edge, reveal one more row at a time within this group.
    func scrollTarget(scroll: CGFloat, viewport: CGFloat) -> Int? {
        let center = (CGFloat(source) + 0.5) * height - initialScroll + translation
        if center < height / 2, scroll > 0 {
            let previous = Int(ceil(scroll / height)) - 1
            return range.contains(previous) ? previous : nil
        }
        if center > viewport - height / 2 {
            let next = Int(floor((scroll + viewport) / height))
            return range.contains(next) ? next : nil
        }
        return nil
    }

    func offset(for id: String, scroll: CGFloat) -> CGFloat {
        if id == self.id { return displacement(scroll: scroll) }
        guard let index = indices[id] else { return 0 }
        let end = destination(scroll: scroll)
        if index > source && index <= end { return -height }
        if index < source && index >= end { return height }
        return 0
    }
}

@MainActor struct MixerPanel: View {
    @ObservedObject var model: MixerModel
    @Environment(PanelPlacement.self) private var placement: PanelPlacement?
    @ObservedObject private var updates: UpdateController
    @StateObject private var systemOutput: SystemOutputModel
    @ObservedObject private var systemInput: SystemOutputModel
    @AppStorage("MixGlide.ShowMicrophone") private var showMicrophone = false
    private var inputVisible: Bool { showMicrophone }
    @Environment(\.openWindow) private var openWindow
    private var panelWidth: CGFloat { model.appearance.layout.panelWidth }
    var showSettings: (() -> Void)?
    var showVolumeScenes: (() -> Void)?
    var dismissPanel: (() -> Void)?
    var screenHeight: CGFloat = NSScreen.main?.visibleFrame.height ?? 800
    @State private var listOffset: CGFloat = 0
    @State private var rowMove: RowMove?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragRows: [AudioApp]?
    @State private var selectedAppID: AudioApp.ID?
    @State private var volumeKeySequence = MixerVolumeKeySequence()
    @State private var arrowVolumeGesture: UUID?
    @State private var volumeDraft: MixerVolumeDraft?
    @State private var focusedIssueRowID: AudioApp.ID?
    @State private var sceneUndoBlocked = false
    @State private var confirmingSoftwareVolumeQuit = false
    @State private var showingMeterHelp = false
    @State private var showingWebAudioHelp = false
    @State private var activityPanelVisible = false
    @State private var systemOutputCancellationRevision: UInt = 0
    @State private var expiredActivityDeadline: ContinuousClock.Instant?
    @FocusState private var focusedControl: MixerPanelFocus?

    init(model: MixerModel, updates: UpdateController, systemOutput: SystemOutputModel,
         systemInput: SystemOutputModel, screenHeight: CGFloat? = nil,
         showSettings: @escaping () -> Void, showVolumeScenes: @escaping () -> Void, dismissPanel: @escaping () -> Void) {
        self.model = model
        self.updates = updates
        self.systemInput = systemInput
        _systemOutput = StateObject(wrappedValue: systemOutput)
        if let screenHeight { self.screenHeight = screenHeight }
        self.showSettings = showSettings
        self.showVolumeScenes = showVolumeScenes
        self.dismissPanel = dismissPanel
    }

    @Environment(\.colorScheme) private var panelScheme
    private var ramp: ThemeColor.Ramp { model.appearance.themeColor.ramp(in: panelScheme) }

    private var rows: [AudioApp] { rowMove?.rows ?? dragRows ?? model.apps }
    private var selectedRow: AudioApp? { rows.first { $0.id == selectedAppID } ?? rows.first }
    private var rowNavigationFocused: Bool { focusedControl == .navigation }

    var body: some View {
        keyboardPanel
        .padding(.top, placement?.detached == true ? PanelPlacement.gripHeight : 0)
        .overlay(alignment: .top) {
            if let placement, placement.detached { PanelGrip(placement: placement, accent: ramp.accent) }
        }
        // Standalone preview hosts have no window glass to composite against.
        .background { if placement == nil { Color(nsColor: .windowBackgroundColor) } }
        .environment(\.mixerRamp, ramp)
        .tint(model.appearance.themeColor.controlTint)
        .preferredColorScheme(model.appearance.palette.scheme)
        .defaultFocus($focusedControl, .navigation)
        .task(id: activityDeadline) { [deadline = activityDeadline] in
            if let deadline { await expireActivity(at: deadline) }
        }
        .onAppear(perform: panelDidActivate)
        .onChange(of: inputVisible, initial: true) { _, visible in
            systemInput.setInputVisible(visible)
        }
        .onChange(of: model.appearance.layout) { _, _ in rowMove = nil }
        .onChange(of: model.sceneChangePending) { _, pending in if pending { rowMove = nil } }
        .onDisappear {
            selectedAppID = nil
            focusedIssueRowID = nil
            panelDidClose()
        }
        .onChange(of: model.needsConsent) { _, presenting in
            if presenting {
                cancelSystemOutputInput()
                cancelVolumeInput()
            }
        }
        .alert(L10n.text("Let MixGlide process the audio of the apps you choose?"), isPresented: $model.needsConsent) {
            Button(L10n.text("Start processing")) {
                if !model.enabled { model.toggleEnabled() }
            }
            Button(L10n.text("Don't Enable"), role: .cancel) { model.deferConsent() }
        } message: {
            Text(L10n.text("macOS will ask for permission to record system audio. MixGlide adjusts audio in memory. It does not capture microphone audio, save recordings, or upload audio. If you deny access, allow MixGlide in System Settings under Privacy & Security → Screen & System Audio Recording, then quit and reopen the app."))
        }
        .alert(L10n.text("Could not safely undo the whole scene."), isPresented: $sceneUndoBlocked) {
            Button(L10n.text("OK"), role: .cancel) {}
        } message: {
            Text(L10n.text("This undo made no changes. Every app changed by the scene must be safe to restore."))
        }
        .alert(L10n.text("Web audio"), isPresented: $showingWebAudioHelp) {
            Button(L10n.text("OK"), role: .cancel) {}
        } message: {
            Text(L10n.text("A web audio stream was detected, but its app could not be identified. Adjust the volume in the page or player."))
        }
        .alert(L10n.text("Quit MixGlide?"), isPresented: $confirmingSoftwareVolumeQuit) {
            Button(L10n.text("Quit MixGlide"), role: .destructive) { NSApplication.shared.terminate(nil) }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.text("Audio may return to its original volume on this device."))
        }
        .background {
            MixerWindowObserver(onActivate: panelDidActivate,
                                onDeactivate: panelDidDeactivate, onClose: panelDidClose,
                                cancelMove: rowMove == nil ? nil : { rowMove = nil })
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .background { panelShortcuts }
    }

    private var activityDeadline: ContinuousClock.Instant? {
        activityPanelVisible ? model.processOutputActivity?.expiresAt : nil
    }

    private var activeAudioStreamIDs: Set<AudioApp.ID> {
        guard let activity = model.processOutputActivity,
              activity.expiresAt != expiredActivityDeadline else { return [] }
        return activity.currentAppIDs(at: ContinuousClock().now)
    }

    private func expireActivity(at deadline: ContinuousClock.Instant) async {
        let clock = ContinuousClock()
        // A stable stream renews its deadline without invalidating the view.
        // Re-read it on wake before clearing a badge.
        var next = deadline
        while !Task.isCancelled {
            do { try await clock.sleep(until: next, tolerance: .zero) }
            catch { return }
            guard !Task.isCancelled, let latest = activityDeadline else { return }
            if latest <= clock.now {
                expiredActivityDeadline = latest
                return
            }
            next = latest
        }
    }

    private func panelDidActivate() {
        activityPanelVisible = true
    }

    private func panelDidDeactivate() {
        cancelSystemOutputInput()
        cancelVolumeInput()
    }

    private func panelDidClose() {
        activityPanelVisible = false
        cancelSystemOutputInput()
        cancelVolumeInput()
    }

    private func cancelSystemOutputInput() {
        systemOutputCancellationRevision &+= 1
    }

    private var keyboardPanel: some View {
        ScrollViewReader { proxy in
            panelContent(compact: panelWidth < 560, proxy: proxy)
                .frame(width: panelWidth)
                .onChange(of: rows.map(\.id)) { _, ids in
                    visibleRowsChanged(ids)
                    scrollToFocusedRow(using: proxy)
                }
                .onChange(of: focusedControl) { (oldFocus: MixerPanelFocus?, focus: MixerPanelFocus?) in
                    focusChanged(from: oldFocus, to: focus)
                    scrollToFocusedRow(using: proxy)
                }
                .onChange(of: selectedRow?.id) { _, id in
                    if arrowVolumeGesture != nil, !volumeKeySequence.owns(appID: id) { finishArrowVolumeGesture() }
                    if rowNavigationFocused { scrollToFocusedRow(using: proxy) }
                }
                .onChange(of: volumeDraft?.invalid) { _, invalid in
                    if invalid == true, let id = volumeDraft?.appID { proxy.scrollTo(id, anchor: .bottom) }
                }
        }
    }

    private var panelShortcuts: some View {
        // The native menu only exists while open. Keep its shortcuts on the panel.
        ZStack {
            if volumeDraft == nil { undoAction }
            settingsAction
            quitAction
        }
        .hidden()
        .accessibilityHidden(true)
    }

    private func visibleRowsChanged(_ ids: [AudioApp.ID]) {
        let fallback: MixerPanelFocus = .actions
        if let draft = volumeDraft, !ids.contains(draft.appID) {
            volumeDraft = nil
            if !model.needsConsent, focusedControl == .row(draft.appID, .volumeField) {
                focusedControl = fallback
            }
        }
        if let id = focusedIssueRowID, !ids.contains(id) {
            focusedIssueRowID = nil
            if !model.needsConsent, focusedControl == nil || focusedControl == .row(id, .issue) {
                focusedControl = fallback
            }
        }
        if !model.needsConsent, case let .row(id, _) = focusedControl, !ids.contains(id) {
            focusedControl = .actions
        }
    }

    private func handleMove(_ event: RowMoveEvent, app: AudioApp) {
        switch event {
        case .begin:
            guard rowMove == nil, dragRows == nil, volumeDraft == nil, !model.needsConsent,
                  !model.sceneChangePending, let source = model.apps.firstIndex(where: { $0.id == app.id }) else { return }
            let group = model.apps.indices.filter {
                model.apps[$0].controllable && model.isPinned(model.apps[$0]) == model.isPinned(app)
            }
            guard let first = group.first, let last = group.last, first != last else { return }
            finishArrowVolumeGesture()
            let indices = Dictionary(uniqueKeysWithValues: model.apps.enumerated().map { ($0.element.id, $0.offset) })
            rowMove = RowMove(rows: model.apps, source: source, indices: indices, range: first...last,
                              height: model.appearance.layout.rowHeight, initialScroll: listOffset)
        case .update(let distance):
            if rowMove?.id == app.id { rowMove?.translation = distance }
        case .drop:
            guard let move = rowMove, move.id == app.id else { return }
            let end = move.destination(scroll: listOffset)
            rowMove = nil
            if end != move.source {
                // Keep the drop in view when keyboard navigation follows the list.
                if rowNavigationFocused { selectedAppID = app.id }
                model.moveApp(app.id, relativeTo: move.rows[end].id, after: end > move.source, snapshot: move.rows)
            }
        case .cancel:
            if rowMove?.id == app.id { rowMove = nil }
        }
    }

    private func panelRow(_ app: AudioApp, compact: Bool, active: Bool, selected: Bool,
                          movable: Bool, proxy: ScrollViewProxy) -> some View {
        let moving = rowMove?.id == app.id
        let offset = rowMove?.offset(for: app.id, scroll: listOffset) ?? 0
        let shape = RoundedRectangle(cornerRadius: model.appearance.layout == .capsule ? 20 : 10)
        return AppRow(model: model, app: app, compact: compact,
                      audioStreamActive: active, keyboardSelected: selected, focusedControl: $focusedControl,
                      volumeDraft: $volumeDraft, dragRowsFrozen: dragRows != nil,
                      onTogglePin: { togglePin(for: app, using: proxy) },
                      onEditingVolume: { editing in
                          if editing { finishArrowVolumeGesture() }
                          dragRows = editing ? model.apps : nil
                      },
                      onMoveRow: movable ? { handleMove($0, app: app) } : nil)
            .background {
                if moving {
                    shape.fill(.regularMaterial)
                        .overlay(shape.strokeBorder(ramp.accent.opacity(0.45)))
                        .shadow(color: .black.opacity(0.22), radius: 4, y: 2)
                        .frame(height: model.appearance.layout.controlHeight)
                        .padding(.horizontal, 5)
                        .allowsHitTesting(false)
                }
            }
            .offset(y: offset)
            .animation(moving || reduceMotion || rowMove == nil ? nil : .easeOut(duration: 0.14), value: offset)
            .zIndex(moving ? 1 : 0)
    }

    private func panelContent(compact: Bool, proxy: ScrollViewProxy) -> some View {
        let rows = rows
        let activeAudioStreamIDs = activeAudioStreamIDs
        let keyboardSelection = rowNavigationFocused && selectedAppID != nil ? (rows.first { $0.id == selectedAppID } ?? rows.first)?.id : nil
        let validationHeight = volumeDraft?.invalid == true ? 20 : 0
        let capsule = model.appearance.layout == .capsule
        let fullHeight = CGFloat(rows.count) * model.appearance.layout.rowHeight + CGFloat(validationHeight)
        let extra = model.globalError != nil || model.permissionNotice != nil || (model.showIntroduction && !model.enabled) ? 100 : 0
        let height = placement?.contentHeight ?? screenHeight
        let available = max(model.appearance.layout.rowHeight, height - 114 - CGFloat(extra) - (inputVisible ? 38 : 0))
        let overflow = fullHeight > available
        let reveal = overflow ? rowMove?.scrollTarget(scroll: listOffset, viewport: available) : nil
        let groups = Dictionary(grouping: rows.filter(\.controllable), by: model.isPinned)

        return VStack(alignment: .leading, spacing: 6) {
            header
                .padding(.bottom, inputVisible ? 0 : 4)
            if inputVisible {
                HStack(spacing: 5) {
                    SystemOutputView(model: systemInput, cancellationRevision: $systemOutputCancellationRevision,
                                     controlsEnabled: !model.needsConsent, slim: capsule, input: true)
                    Button {
                        cancelSystemOutputInput()
                        showMicrophone = false
                    } label: {
                        Image(systemName: "chevron.up").frame(width: 28, height: 28).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).mixerHover()
                    .help(L10n.text("Hide microphone controls"))
                    .accessibilityLabel(L10n.text("Hide microphone controls"))
                }
                .padding(.horizontal, 9)
                .frame(minHeight: 32)
                .padding(.bottom, 4)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(L10n.text("System input"))
            }
            if model.showIntroduction && !model.enabled && model.globalError == nil { introduction }
            if let error = model.globalError {
                Text(error).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12)
            } else if let permission = model.permissionNotice {
                HStack {
                    Text(permissionMessage(permission))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if permission == .systemUnverified { systemSettingsButton }
                }
                .padding(.horizontal, 12)
            }
            if rows.isEmpty {
                Text(model.hasUnidentifiedWebAudio
                     ? L10n.text("Web audio detected. Adjust volume in the player.")
                     : L10n.text("Apps appear here when they play audio."))
                    .foregroundStyle(.secondary)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 72)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(rows) { app in
                            panelRow(app, compact: compact, active: activeAudioStreamIDs.contains(app.id),
                                     selected: keyboardSelection == app.id,
                                     movable: app.controllable && (groups[model.isPinned(app)]?.count ?? 0) > 1,
                                     proxy: proxy)
                                .id(app.id)
                        }
                    }
                }
                .frame(height: min(available, fullHeight))
                .task(id: reveal) {
                    guard let reveal, rows.indices.contains(reveal) else { return }
                    do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
                    guard let move = rowMove, move.scrollTarget(scroll: listOffset, viewport: available) == reveal else { return }
                    proxy.scrollTo(rows[reveal].id, anchor: CGFloat(reveal) * move.height < listOffset ? .top : .bottom)
                }
                .scrollDisabled(!overflow)
                .scrollIndicators(overflow ? .automatic : .hidden)
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.contentOffset.y + geometry.contentInsets.top
                } action: { _, offset in listOffset = offset }
                .background {
                    MixerVolumeWheel(model: model, rows: rows, layout: model.appearance.layout,
                                     offset: overflow ? listOffset : 0,
                                     blocked: volumeDraft != nil || dragRows != nil || arrowVolumeGesture != nil || rowMove != nil)
                        .allowsHitTesting(false)
                }
            }
        }
        .padding(.horizontal, capsule ? 7 : 12)
        .padding(.vertical, model.appearance.layout.verticalInset)
    }

    private var introduction: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable().frame(width: 36, height: 36).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.text("Adjust each app separately")).font(.headline)
                Text(L10n.text("MixGlide adjusts playback on this Mac using system audio access. No microphone audio is captured or recorded."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(L10n.text("Enable app processing")) { model.needsConsent = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.sceneChangePending || model.needsConsent)
                    Button(L10n.text("Later")) { model.dismissIntroduction() }
                        .buttonStyle(.borderless)
                }
                .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(ramp.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 6)
    }

    private var systemSettingsButton: some View {
        Button(L10n.text("Open System Settings")) {
            if let settings = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
                NSWorkspace.shared.openApplication(at: settings, configuration: .init(), completionHandler: nil)
            }
        }
        .controlSize(.small)
        .fixedSize()
    }

    private var showMeterWarning: Bool {
        model.liveMetersEnabled && model.showMeterPermissionGuidance && model.permissionNotice == nil
            && model.globalError == nil && !model.needsConsent
    }

    private var meterPermissionGuidance: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text("Live Levels Unavailable")).font(.headline)
            Text(L10n.text("If you hear audio but see no levels, check MixGlide under Privacy & Security → Screen & System Audio Recording in System Settings."))
                .fixedSize(horizontal: false, vertical: true)
            systemSettingsButton
        }
        .frame(width: 252, alignment: .leading)
        .padding(14)
    }

    private func permissionMessage(_ permission: MixerPermissionNotice) -> String {
        switch permission {
        case .appDeclined:
            L10n.text("App processing is off. Changes are saved for later.")
        case .systemUnverified:
            L10n.text("System audio permission could not be verified. If macOS denied access, allow MixGlide in System Settings and reopen it.")
        }
    }

    private var actionNotice: String? {
        let notices = [
            showMeterWarning ? L10n.text("Live Levels Unavailable") : nil,
            updates.availableVersion == nil ? nil : updates.actionTitle
        ].compactMap { $0 }
        return notices.isEmpty ? nil : notices.joined(separator: " · ")
    }

    private var header: some View {
        let slim = model.appearance.layout == .capsule
        return HStack(spacing: 5) {
            SystemOutputView(model: systemOutput, cancellationRevision: $systemOutputCancellationRevision,
                             controlsEnabled: !model.needsConsent, slim: slim, softwareOutput: model.softwareOutput,
                             savedVolumes: model.softwareVolumes,
                             canOfferSoftware: { uid in
                                 model.outputInventoryKnown && model.devices.contains { $0.uid == uid && $0.profile == .stereo }
                             },
                             enableSoftware: model.enableSoftwareOutput,
                             disableSoftware: model.disableSoftwareOutput,
                             changeSoftware: model.changeSoftwareOutput)
            if !model.enabled && (!model.showIntroduction || model.globalError != nil) {
                processingStatus
            }
            HeaderMenuButton(actions: headerActions)
                .frame(width: 28, height: 28)
                .overlay {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .medium))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .overlay(alignment: .topTrailing) {
                    if showMeterWarning || updates.availableVersion != nil {
                        Circle().fill(showMeterWarning ? Color.orange : ramp.accent).frame(width: 6, height: 6).padding(2)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .popover(isPresented: $showingMeterHelp, arrowEdge: .bottom) { meterPermissionGuidance }
                .onChange(of: showMeterWarning) { _, visible in
                    if !visible { showingMeterHelp = false }
                }
                .mixerHover()
                .focused($focusedControl, equals: .actions)
                .accessibilityLabel(L10n.text("MixGlide Actions"))
                .accessibilityValue(actionNotice ?? "")
                .help(actionNotice ?? L10n.text("MixGlide Actions"))
        }
        .padding(.horizontal, 9)
        .frame(minHeight: 32)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("System Output"))
        .focusable()
        .focused($focusedControl, equals: .navigation)
        // The header owns arrow navigation. Show focus on the selected app.
        .focusEffectDisabled()
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .escape],
                    phases: [.down, .repeat, .up], action: handleNavigationKey)
        .accessibilityValue(rowNavigationFocused ? selectedRow?.name ?? "" : "")
        .accessibilityHint(L10n.text("Use the up and down arrows to select an app, and the left and right arrows to change its volume."))
        .contextMenu { headerActions }
    }

    @ViewBuilder private var processingStatus: some View {
        Button { model.needsConsent = true } label: {
            Image(systemName: "power").foregroundStyle(.orange).frame(width: 24, height: 24)
        }
        .buttonStyle(.plain)
        .disabled(model.sceneChangePending || model.needsConsent)
        .accessibilityLabel(L10n.text("Enable app processing"))
        .help(L10n.text("App processing is off. Changes are saved for later."))
    }

    private func requestQuit() {
        if model.softwareOutput?.returningToOriginalVolumeMayBeLouder == true {
            confirmingSoftwareVolumeQuit = true
        } else {
            NSApplication.shared.terminate(nil)
        }
    }

    private var showRetryAll: Bool {
        if model.globalError != nil || model.permissionNotice == .systemUnverified { return true }
        return model.apps.contains { app in
            switch model.rowIssue(for: app) {
            case .routingFailed, .safetyWarning, .outputUnavailable: return true
            case .status, nil: return false
            }
        }
    }

    @ViewBuilder private var headerActions: some View {
        if let placement {
            Button(placement.detached ? L10n.text("Return to Menu Bar") : L10n.text("Switch to Floating Window")) {
                cancelVolumeInput()
                placement.toggleMode()
            }
            if placement.detached {
                Toggle(L10n.text("Always on Top"), isOn: Binding(
                    get: { placement.alwaysOnTop },
                    set: { if $0 != placement.alwaysOnTop { placement.toggleAlwaysOnTop() } }
                ))
            }
        }
        let classic = model.appearance.layout == .classic
        Button(classic ? L10n.text("Switch to Capsule Layout") : L10n.text("Switch to Classic Layout")) {
            cancelVolumeInput()
            model.appearance.layout = classic ? .capsule : .classic
        }
        Toggle(L10n.text("Show microphone controls"), isOn: Binding(
            get: { inputVisible },
            set: { value in
                cancelSystemOutputInput()
                showMicrophone = value
            }
        ))
        if model.hasManualOrder {
            Button(L10n.text("Restore Default Order")) {
                cancelVolumeInput()
                model.resetAppOrder()
            }
        }
        Divider()
        Button(L10n.text("Volume Scenes…")) {
            cancelVolumeInput()
            if let showVolumeScenes { showVolumeScenes() }
            else {
                NSApp.activate()
                openWindow(id: volumeScenesWindowID)
            }
        }
        undoAction
        Divider()
        Toggle(L10n.text("Live Levels"), isOn: Binding(
            get: { model.liveMetersEnabled },
            set: { if $0 != model.liveMetersEnabled { model.toggleLiveMeters() } }
        ))
        Button(model.enabled ? L10n.text("Pause audio processing") : L10n.text("Enable audio processing")) {
            if model.enabled {
                model.toggleEnabled()
            } else {
                model.needsConsent = true
            }
        }
        .disabled(model.sceneChangePending)
        let retry = showRetryAll
        if showMeterWarning || retry || model.hasUnidentifiedWebAudio {
            Divider()
        }
        if showMeterWarning {
            Button { showingMeterHelp = true } label: {
                Label(L10n.text("Live Levels Unavailable…"), systemImage: "exclamationmark.triangle")
            }
        }
        if retry {
            Button(L10n.text("Retry Audio Connections")) { model.retryAll() }
                .disabled(model.sceneChangePending)
        }
        if model.hasUnidentifiedWebAudio {
            Button(L10n.text("Web Audio Controls…")) { showingWebAudioHelp = true }
        }
        Divider()
        settingsAction
        Button {
            cancelVolumeInput()
            if placement?.detached != true { dismissPanel?() }
            if updates.availability == .ready {
                updates.check()
            } else {
                NSWorkspace.shared.open(UpdateController.releases)
            }
        } label: {
            if updates.availableVersion != nil {
                Label {
                    Text(updates.actionTitle)
                } icon: {
                    Image(systemName: "circle.fill").symbolRenderingMode(.palette).foregroundStyle(ramp.accent)
                }
            } else {
                Text(updates.actionTitle)
            }
        }
        .disabled(updates.availability == .ready && !updates.canCheck)
        Divider()
        quitAction
    }

    private var quitAction: some View {
        Button(L10n.text("Quit MixGlide"), action: requestQuit)
            .keyboardShortcut("q")
    }

    private var undoAction: some View {
        Button(model.isSceneUndoPending ? L10n.text("Undo Volume Scene") : L10n.text("Undo Last Adjustment")) {
            volumeDraft = nil
            model.undoAudioChange { sceneUndoBlocked = true }
        }
        .disabled(model.sceneChangePending || (!model.canUndoAudioChange && !model.isSceneUndoPending))
        .keyboardShortcut("z")
    }

    private var settingsAction: some View {
        Button(L10n.text("Settings…")) {
            cancelVolumeInput()
            showSettings?()
        }
        .keyboardShortcut(",", modifiers: .command)
    }

    private func focusChanged(from oldFocus: MixerPanelFocus?, to focus: MixerPanelFocus?) {
        if focus != .navigation { finishArrowVolumeGesture() }
        if let draft = volumeDraft {
            let field: MixerPanelFocus = .row(draft.appID, .volumeField)
            if oldFocus == field, focus != field { volumeDraft = nil }
        }
        if case let .row(id, _) = focus { selectedAppID = id }
        if case let .row(id, .issue) = focus {
            focusedIssueRowID = id
        } else if focus != nil {
            focusedIssueRowID = nil
        }
    }

    private func scrollToFocusedRow(using proxy: ScrollViewProxy) {
        if rowNavigationFocused, let id = selectedRow?.id {
            proxy.scrollTo(id)
        } else if case let .row(id, _) = focusedControl, rows.contains(where: { $0.id == id }) {
            proxy.scrollTo(id)
        }
    }

    private func togglePin(for app: AudioApp, using proxy: ScrollViewProxy) {
        let oldRows = rows
        let focus = focusedControl
        model.togglePinned(app)
        let remaining = model.apps
        guard !remaining.contains(where: { $0.id == app.id }),
              let index = oldRows.firstIndex(where: { $0.id == app.id }) else { return }

        let controllableIDs = Set(remaining.filter(\.controllable).map(\.id))
        let next = oldRows[(index + 1)...].first { controllableIDs.contains($0.id) }
        let previous = oldRows[..<index].last { controllableIDs.contains($0.id) }
        let replacement = next ?? previous ?? remaining.first(where: \.controllable)
        if selectedAppID == app.id { selectedAppID = replacement?.id }
        // A pointer or context menu action should not move an unrelated keyboard focus.
        guard case let .row(id, _) = focus, id == app.id else { return }
        if let replacement {
            proxy.scrollTo(replacement.id)
            focusedControl = .row(replacement.id, .output)
        } else {
            focusedControl = .actions
        }
    }

    private func finishArrowVolumeGesture() {
        if let gesture = arrowVolumeGesture { model.endVolumeGesture(gesture) }
        arrowVolumeGesture = nil
        volumeKeySequence.reset()
    }

    private func cancelVolumeInput() {
        rowMove = nil
        volumeDraft = nil
        dragRows = nil
        finishArrowVolumeGesture()
    }

    private func handleNavigationKey(_ press: KeyPress) -> KeyPress.Result {
        guard rowNavigationFocused else { return .ignored }
        if press.phase == .up {
            guard volumeKeySequence.owns(key: press.key.character) else { return .ignored }
            finishArrowVolumeGesture()
            return .handled
        }
        // macOS can mark plain arrow keys as numeric-pad and function keys.
        guard !model.needsConsent,
              press.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return .ignored }
        if press.key == .escape {
            guard press.phase == .down else { return .handled }
            finishArrowVolumeGesture()
            // Only dismiss the panel that received this key, with native menus and controls outside this focus.
            guard let panel = NSApp.currentEvent?.window, panel.isKeyWindow else { return .ignored }
            if let dismissPanel { dismissPanel() }
            else { panel.orderOut(nil) }
            return .handled
        }
        let apps = rows
        guard let app = selectedRow, let index = apps.firstIndex(where: { $0.id == app.id }) else {
            return .ignored
        }
        switch press.key {
        case .upArrow, .downArrow:
            finishArrowVolumeGesture()
            let offset = press.key == .upArrow ? -1 : 1
            let next = min(apps.count - 1, max(0, index + offset))
            selectedAppID = apps[next].id
        case .leftArrow, .rightArrow:
            if press.phase == .down { finishArrowVolumeGesture() }
            guard app.controllable else { return .ignored }
            // A held key must keep its initial row and its own gesture token.
            guard volumeKeySequence.accepts(appID: app.id, key: press.key.character,
                                            isRepeat: press.phase == .repeat) else {
                if volumeKeySequence.owns(key: press.key.character) { finishArrowVolumeGesture() }
                return .handled
            }
            if press.phase == .down { arrowVolumeGesture = model.beginVolumeGesture(for: app) }
            guard let gesture = arrowVolumeGesture else { return .handled }
            selectedAppID = app.id
            let offset = press.key == .leftArrow ? -1.0 : 1.0
            let current = model.preference(app).volume
            let next = min(100, max(0, current + offset))
            if next != current { model.setVolume(for: app, to: next, gesture: gesture) }
        default:
            return .ignored
        }
        return .handled
    }
}

private struct MixerWindowObserver: NSViewRepresentable {
    let onActivate: () -> Void
    let onDeactivate: () -> Void
    let onClose: () -> Void
    let cancelMove: (() -> Void)?

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.onActivate = onActivate
        view.onDeactivate = onDeactivate
        view.onClose = onClose
        view.cancelMove = cancelMove
        return view
    }

    func updateNSView(_ view: ObserverView, context: Context) {
        view.onActivate = onActivate
        view.onDeactivate = onDeactivate
        view.onClose = onClose
        view.cancelMove = cancelMove
    }

    static func dismantleNSView(_ view: ObserverView, coordinator: ()) {
        view.stopObserving()
        view.onActivate = nil
        view.onDeactivate = nil
        view.onClose = nil
        view.cancelMove = nil
    }

    final class ObserverView: NSView {
        var onActivate: (() -> Void)?
        var onDeactivate: (() -> Void)?
        var onClose: (() -> Void)?
        private weak var observedWindow: NSWindow?
        private var keyMonitor: Any?
        var cancelMove: (() -> Void)? {
            didSet {
                if cancelMove == nil {
                    if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
                    keyMonitor = nil
                } else if keyMonitor == nil {
                    // The previous selection or its slider can still have keyboard focus.
                    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                        guard let self, let window = self.window, event.window === window,
                              let cancelMove = self.cancelMove else { return event }
                        switch event.keyCode {
                        case 53: cancelMove(); return nil
                        case 123...126: return nil
                        default: return event
                        }
                    }
                }
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window !== observedWindow else { return }
            stopObserving()
            guard let window else { return }
            observedWindow = window
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(windowActivated),
                               name: NSWindow.didBecomeKeyNotification, object: window)
            center.addObserver(self, selector: #selector(windowDeactivated),
                               name: NSWindow.didResignKeyNotification, object: window)
            center.addObserver(self, selector: #selector(windowDeactivated),
                               name: NSWindow.willCloseNotification, object: window)
        }

        func stopObserving() {
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: observedWindow)
            center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: observedWindow)
            center.removeObserver(self, name: NSWindow.willCloseNotification, object: observedWindow)
            observedWindow = nil
        }

        @objc private func windowActivated(_ notification: Notification) {
            guard let observedWindow, notification.object as? NSWindow === observedWindow else { return }
            onActivate?()
        }

        @objc private func windowDeactivated(_ notification: Notification) {
            guard let observedWindow, notification.object as? NSWindow === observedWindow else { return }
            if notification.name == NSWindow.willCloseNotification {
                onClose?()
                return
            }
            onDeactivate?()
            // A child menu or popover may temporarily make a still visible panel resign key.
            DispatchQueue.main.async { [weak self, weak observedWindow] in
                guard let self, let observedWindow, self.observedWindow === observedWindow,
                      !observedWindow.isVisible else { return }
                self.onClose?()
            }
        }
    }
}
