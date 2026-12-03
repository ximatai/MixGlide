import SwiftUI
import Accessibility
import AppKit

enum MixerRowControl: Hashable {
    case pin, volume, volumeValue, volumeField, mute, output, issue
}

enum MixerPanelFocus: Hashable {
    case navigation, actions, search, clearSearch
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

@MainActor struct MixerPanel: View {
    @ObservedObject var model: MixerModel
    @StateObject private var systemOutput = SystemOutputModel()
    @Environment(\.openWindow) private var openWindow
    var panelWidth: CGFloat = 520
    @State private var dragRows: [AudioApp]?
    @State private var selectedAppID: AudioApp.ID?
    @State private var volumeKeySequence = MixerVolumeKeySequence()
    @State private var arrowVolumeGesture: UUID?
    @State private var volumeDraft: MixerVolumeDraft?
    @State private var focusedIssueRowID: AudioApp.ID?
    @State private var sceneUndoBlocked = false
    @State private var searchQuery: String?
    @State private var searchReturnFocus: MixerPanelFocus?
    @State private var panelWindow = MixerPanelWindowReference()
    @State private var activityPanelVisible = false
    @State private var systemOutputCancellationRevision: UInt = 0
    @State private var expiredActivityDeadline: ContinuousClock.Instant?
    @FocusState private var focusedControl: MixerPanelFocus?

    private var availableRows: [AudioApp] { dragRows ?? model.apps }
    private var rows: [AudioApp] { matchingRows(availableRows) }

    private func matchingRows(_ apps: [AudioApp]) -> [AudioApp] {
        guard let searchQuery else { return apps }
        return apps.filter {
            $0.controllable && MixerPanelSearch.matches(query: searchQuery, name: $0.name, bundleID: $0.id)
        }
    }
    private var selectedRow: AudioApp? { rows.first { $0.id == selectedAppID } ?? rows.first }
    private var rowNavigationFocused: Bool { focusedControl == .navigation }

    var body: some View {
        keyboardPanel
        .defaultFocus($focusedControl, .navigation)
        .onExitCommand(perform: searchExitAction)
        .task(id: activityDeadline) { [deadline = activityDeadline] in
            if let deadline { await expireActivity(at: deadline) }
        }
        .onAppear(perform: panelDidActivate)
        .onDisappear {
            selectedAppID = nil
            focusedIssueRowID = nil
            panelDidClose()
        }
        .onChange(of: model.needsConsent) { _, presenting in
            if presenting {
                cancelSystemOutputInput()
                clearPanelInput()
            }
        }
        .alert(L10n.text("Let AppMixer process the audio of the apps you choose?"), isPresented: $model.needsConsent) {
            Button(L10n.text("Start processing")) {
                if !model.enabled { model.toggleEnabled() }
            }
            Button(L10n.text("Don't Enable"), role: .cancel) { model.deferConsent() }
        } message: {
            Text(L10n.text("macOS will ask for permission to record system audio. AppMixer adjusts audio in memory. It does not use the microphone, save recordings, or upload audio. If you deny access, allow AppMixer in System Settings under Privacy & Security → Screen & System Audio Recording, then quit and reopen the app."))
        }
        .alert(L10n.text("Could not safely undo the whole scene."), isPresented: $sceneUndoBlocked) {
            Button(L10n.text("OK"), role: .cancel) {}
        } message: {
            Text(L10n.text("This undo made no changes. Every app changed by the scene must be safe to restore."))
        }
        .background {
            MixerWindowDeactivationObserver(windowReference: panelWindow,
                                           onActivate: panelDidActivate,
                                           onDeactivate: panelDidDeactivate, onClose: panelDidClose)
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
        if clock.now < deadline {
            do {
                try await clock.sleep(until: deadline, tolerance: .zero)
            } catch {
                return
            }
        }
        guard !Task.isCancelled, activityDeadline == deadline else { return }
        expiredActivityDeadline = deadline
    }

    private func panelDidActivate() {
        activityPanelVisible = true
        systemOutput.start()
    }

    private func panelDidDeactivate() {
        cancelSystemOutputInput()
        cancelVolumeInput()
    }

    private func panelDidClose() {
        activityPanelVisible = false
        cancelSystemOutputInput()
        systemOutput.stop()
        clearPanelInput()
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
        VStack {
            Button(L10n.text("Find App…")) {
                guard let window = panelWindow.window, window.isKeyWindow, window.isVisible else { return }
                openSearch()
            }
            .keyboardShortcut("f", modifiers: .command)
            Button(L10n.text("Quit AppMixer")) { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
        }
        .hidden()
        .accessibilityHidden(true)
    }

    private var searchExitAction: (() -> Void)? {
        guard searchQuery != nil else { return nil }
        return { handleSearchExit() }
    }

    private func visibleRowsChanged(_ ids: [AudioApp.ID]) {
        let fallback: MixerPanelFocus = searchQuery == nil ? .actions : .search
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
        if searchQuery != nil, !model.needsConsent, case let .row(id, _) = focusedControl, !ids.contains(id) {
            focusedControl = .search
        }
    }

    private var emptyRowsMessage: String {
        guard let searchQuery else { return L10n.text("Apps appear here when they play audio.") }
        return searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? L10n.text("No searchable apps.")
            : L10n.text("No apps match your search.")
    }

    private func panelContent(compact: Bool, proxy: ScrollViewProxy) -> some View {
        let rows = rows
        let activeAudioStreamIDs = activeAudioStreamIDs
        let keyboardSelection = rowNavigationFocused ? (rows.first { $0.id == selectedAppID } ?? rows.first)?.id : nil
        let validationHeight = volumeDraft?.invalid == true ? 20 : 0

        return VStack(alignment: .leading, spacing: 8) {
            header
            SystemOutputView(model: systemOutput, cancellationRevision: $systemOutputCancellationRevision,
                             controlsEnabled: !model.needsConsent)
            Divider().padding(.horizontal, 12)
            if let searchQuery { searchField(query: searchQuery) }
            if let error = model.globalError {
                Text(error).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12)
            } else if let permission = model.permissionNotice {
                Text(permissionMessage(permission))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
            }
            if rows.isEmpty {
                Text(emptyRowsMessage)
                    .foregroundStyle(.secondary)
                    .font(.callout)
                    .frame(maxWidth: .infinity, minHeight: 72)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(rows) { app in
                            AppRow(model: model, app: app, compact: compact,
                                   audioStreamActive: activeAudioStreamIDs.contains(app.id),
                                   keyboardSelected: keyboardSelection == app.id, focusedControl: $focusedControl,
                                   volumeDraft: $volumeDraft, dragRowsFrozen: dragRows != nil,
                                   onTogglePin: { togglePin(for: app, using: proxy) },
                                   onEditingVolume: { editing in
                                       if editing { finishArrowVolumeGesture() }
                                       dragRows = editing ? model.apps : nil
                                   })
                                .id(app.id)
                            if app.id != rows.last?.id {
                                Divider().padding(.leading, 42)
                            }
                        }
                    }
                }
                .frame(height: min(420, CGFloat(rows.count * 47 + validationHeight)))
            }
        }
        .padding(10)
    }

    private func searchField(query: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(L10n.text("Search Apps"), text: Binding(get: { searchQuery ?? "" }, set: { value in
                if searchQuery != nil { searchQuery = value }
            }))
            .textFieldStyle(.roundedBorder)
            .focused($focusedControl, equals: .search)
            .accessibilityLabel(L10n.text("Search Apps"))
            .accessibilityHint(L10n.text("Search by app name or bundle ID."))
            .onAppear {
                if searchQuery != nil { focusedControl = .search }
            }
            Button {
                searchQuery = ""
                focusedControl = .search
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(query.isEmpty)
            .mixerHover(enabled: !query.isEmpty)
            .focused($focusedControl, equals: .clearSearch)
            .accessibilityLabel(L10n.text("Clear Search"))
            .help(L10n.text("Clear Search"))
        }
        .padding(.horizontal, 12)
    }

    private func openSearch() {
        guard !model.needsConsent, dragRows == nil else { return }
        finishArrowVolumeGesture()
        if searchQuery == nil {
            selectedAppID = selectedRow?.id
            searchReturnFocus = focusedControl
            volumeDraft = nil
            searchQuery = ""
        } else {
            focusedControl = .search
        }
    }

    private func handleSearchExit() {
        guard searchQuery != nil, !model.needsConsent else { return }
        if let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat { return }
        // Let the native field editor cancel marked IME text before closing anything.
        if (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true { return }
        if case let .row(id, .volumeField) = focusedControl {
            if volumeDraft?.appID == id {
                volumeDraft = nil
                focusedControl = .row(id, .volumeValue)
            }
            return
        }
        closeSearch()
    }

    private func closeSearch() {
        finishArrowVolumeGesture()
        let target: MixerPanelFocus?
        if case .row = focusedControl {
            target = focusedControl
        } else {
            target = searchReturnFocus
        }
        searchQuery = nil
        searchReturnFocus = nil
        focusedControl = restoredSearchFocus(target)
    }

    private func restoredSearchFocus(_ target: MixerPanelFocus?) -> MixerPanelFocus {
        if target == .actions { return .actions }
        guard case let .row(id, control) = target,
              let app = availableRows.first(where: { $0.id == id }), app.controllable else { return .navigation }
        switch control {
        case .volumeField: return .row(id, .volumeValue)
        case .issue where model.rowIssue(for: app) == nil: return .row(id, .output)
        default: return .row(id, control)
        }
    }

    private func permissionMessage(_ permission: MixerPermissionNotice) -> String {
        switch permission {
        case .appDeclined:
            L10n.text("Audio processing was declined in AppMixer. Use AppMixer Actions to enable it.")
        case .systemUnverified:
            L10n.text("System audio permission could not be verified. If macOS denied access, allow AppMixer in System Settings and reopen it.")
        }
    }

    private var header: some View {
        HStack {
            Text("AppMixer")
                .font(.headline)
                .padding(.leading, 12)
                .focusable()
                .focused($focusedControl, equals: .navigation)
                .focusEffectDisabled(!rows.isEmpty)
                .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .escape],
                            phases: [.down, .repeat, .up], action: handleNavigationKey)
                .accessibilityValue(rowNavigationFocused ? selectedRow?.name ?? "" : "")
                .accessibilityHint(L10n.text("Use the up and down arrows to select an app, and the left and right arrows to change its volume."))
                .contextMenu { headerActions }
            Spacer(minLength: 12)
            Menu {
                headerActions
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(minWidth: 24, minHeight: 22)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .mixerHover()
            .focused($focusedControl, equals: .actions)
            .accessibilityLabel(L10n.text("AppMixer Actions"))
            .help(L10n.text("AppMixer Actions"))
            .padding(.trailing, 12)
        }
        .frame(minHeight: 32)
    }

    @ViewBuilder private var headerActions: some View {
        Button(L10n.text("Find App…"), action: openSearch)
        Divider()
        Button(L10n.text("Add Favorite App…")) { model.chooseApplicationToPin() }
        pinnedOrderMenu
        Button(L10n.text("Volume Scenes…")) {
            cancelVolumeInput()
            NSApp.activate()
            openWindow(id: volumeScenesWindowID)
        }
        Divider()
        Button(model.enabled ? L10n.text("Pause audio processing") : L10n.text("Enable audio processing")) {
            if model.enabled {
                model.toggleEnabled()
            } else {
                model.needsConsent = true
            }
        }
        .disabled(model.sceneChangePending)
        Button(model.isSceneUndoPending ? L10n.text("Undo Volume Scene") : L10n.text("Undo Volume or Mute Change")) {
            volumeDraft = nil
            model.undoAudioChange { sceneUndoBlocked = true }
        }
        .disabled(model.sceneChangePending || (!model.canUndoAudioChange && !model.isSceneUndoPending))
        Button(L10n.text("Retry")) { model.retry() }
            .disabled(model.sceneChangePending)
        Button(L10n.text("Copy Diagnostics")) { model.copyDiagnostics() }
        Divider()
        Button(L10n.text("Quit AppMixer")) { NSApplication.shared.terminate(nil) }
    }

    private var pinnedOrderMenu: some View {
        let pinnedApps = model.orderedPinnedApps
        let duplicateNames = Set(Dictionary(grouping: pinnedApps, by: \.name)
            .filter { $0.value.count > 1 }.keys)

        return Menu(L10n.text("Arrange Favorite Apps")) {
            ForEach(pinnedApps) { app in
                let name = duplicateNames.contains(app.name) ? L10n.text("%1$@ (%2$@)", app.name, app.id) : app.name
                Button(L10n.text("Move %@ Up", name)) { movePinnedApp(app.id, by: -1) }
                    .disabled(!model.canMovePinnedApp(app.id, by: -1))
                Button(L10n.text("Move %@ Down", name)) { movePinnedApp(app.id, by: 1) }
                    .disabled(!model.canMovePinnedApp(app.id, by: 1))
                if app.id != pinnedApps.last?.id { Divider() }
            }
        }
        .disabled(pinnedApps.count < 2)
    }

    private func movePinnedApp(_ id: AudioApp.ID, by offset: Int) {
        guard model.canMovePinnedApp(id, by: offset) else { return }
        // A pointer-opened menu may leave the field as the logical focus.
        if let draft = volumeDraft, focusedControl == .row(draft.appID, .volumeField) {
            focusedControl = .actions
        }
        volumeDraft = nil
        model.movePinnedApp(id, by: offset)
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
        let allRemaining = model.apps
        guard !allRemaining.contains(where: { $0.id == app.id }),
              let index = oldRows.firstIndex(where: { $0.id == app.id }) else { return }

        let remaining = matchingRows(allRemaining)
        let controllableIDs = Set(remaining.filter(\.controllable).map(\.id))
        let next = oldRows[(index + 1)...].first { controllableIDs.contains($0.id) }
        let previous = oldRows[..<index].last { controllableIDs.contains($0.id) }
        let replacement = next ?? previous ?? remaining.first(where: \.controllable)
        if selectedAppID == app.id { selectedAppID = replacement?.id }
        // A pointer or context menu action should not move an unrelated keyboard focus.
        guard case let .row(id, _) = focus, id == app.id else { return }
        if let replacement {
            proxy.scrollTo(replacement.id)
            focusedControl = .row(replacement.id, .pin)
        } else {
            focusedControl = searchQuery == nil ? .actions : .search
        }
    }

    private func finishArrowVolumeGesture() {
        if let gesture = arrowVolumeGesture { model.endVolumeGesture(gesture) }
        arrowVolumeGesture = nil
        volumeKeySequence.reset()
    }

    private func cancelVolumeInput() {
        volumeDraft = nil
        dragRows = nil
        finishArrowVolumeGesture()
    }

    private func clearPanelInput() {
        searchQuery = nil
        searchReturnFocus = nil
        cancelVolumeInput()
    }

    private func handleNavigationKey(_ press: KeyPress) -> KeyPress.Result {
        guard rowNavigationFocused else { return .ignored }
        if press.phase == .up {
            guard volumeKeySequence.owns(key: press.key.character) else { return .ignored }
            finishArrowVolumeGesture()
            return .handled
        }
        guard !model.needsConsent, press.modifiers.isEmpty else { return .ignored }
        if press.key == .escape {
            guard press.phase == .down else { return .handled }
            if searchQuery != nil {
                closeSearch()
                return .handled
            }
            finishArrowVolumeGesture()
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

@MainActor private final class MixerPanelWindowReference {
    weak var window: NSWindow?
}

private struct MixerWindowDeactivationObserver: NSViewRepresentable {
    let windowReference: MixerPanelWindowReference
    let onActivate: () -> Void
    let onDeactivate: () -> Void
    let onClose: () -> Void

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.windowReference = windowReference
        view.onActivate = onActivate
        view.onDeactivate = onDeactivate
        view.onClose = onClose
        return view
    }

    func updateNSView(_ view: ObserverView, context: Context) {
        view.onActivate = onActivate
        view.onDeactivate = onDeactivate
        view.onClose = onClose
    }

    static func dismantleNSView(_ view: ObserverView, coordinator: ()) {
        view.stopObserving()
        view.onActivate = nil
        view.onDeactivate = nil
        view.onClose = nil
    }

    final class ObserverView: NSView {
        var windowReference: MixerPanelWindowReference?
        var onActivate: (() -> Void)?
        var onDeactivate: (() -> Void)?
        var onClose: (() -> Void)?
        private weak var observedWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window !== observedWindow else { return }
            stopObserving()
            guard let window else { return }
            observedWindow = window
            windowReference?.window = window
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
            if windowReference?.window === observedWindow { windowReference?.window = nil }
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

@MainActor struct AppRow: View {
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
    @State private var sliderGesture: UUID?
    @State private var sliderEditing = false
    @State private var restoreVolumeValueFocus = false
    @State private var issuePresented = false
    @State private var issueOpenedFromKeyboardFocus = false

    private var issueFocus: MixerPanelFocus { .row(app.id, .issue) }
    private var preference: Preference { model.preference(app) }

    var body: some View {
        let preference = preference
        let percent = L10n.percent(preference.volume)
        let issue = model.rowIssue(for: app)

        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: compact ? 3 : 7) {
                pinButton
                appIcon

                Text(app.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .frame(width: compact ? 66 : 104, alignment: .leading)
                    .help(app.name)
                    .accessibilityLabel(audioStreamActive ? L10n.text("%@, audio stream active", app.name) : app.name)

                Slider(value: Binding(get: { self.preference.volume }, set: updateSliderVolume),
                       in: 0...100, step: 1, onEditingChanged: sliderEditingChanged)
                .frame(width: 180)
                .focused(focusedControl, equals: .row(app.id, .volume))
                .opacity(preference.muted ? 0.4 : 1)
                .accessibilityLabel(L10n.text("Volume for %@", app.name))
                .accessibilityValue(preference.muted ? L10n.text("%@ when unmuted", percent) : percent)
                .disabled(!app.controllable)
                .mixerHover(enabled: app.controllable, strength: .slider)

                volumeValue(percent)

                Button { model.toggleMute(for: app) } label: {
                    Image(systemName: preference.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 11))
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .focused(focusedControl, equals: .row(app.id, .mute))
                .disabled(!app.controllable)
                .mixerHover(enabled: app.controllable)
                .accessibilityLabel(preference.muted ? L10n.text("Unmute %@", app.name) : L10n.text("Mute %@", app.name))
                .help(preference.muted ? L10n.text("Unmute and restore %@", percent) : L10n.text("Mute"))

                outputMenu(issue: issue)
                issueSlot(issue)
            }
            if volumeDraft?.appID == app.id, volumeDraft?.invalid == true {
                Text(L10n.text("Enter a whole number from 0 to 100."))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.leading, compact ? 58 : 64)
            }
        }
        .frame(width: compact ? 489 : 589, alignment: .leading)
        .padding(.horizontal, compact ? 5 : 8)
        .padding(.vertical, 9)
        .background {
            if keyboardSelected {
                RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.12))
            }
        }
        .onDisappear { sliderEditingChanged(false) }
        .onChange(of: dragRowsFrozen) { _, frozen in
            if !frozen { sliderEditingChanged(false) }
        }
        .onChange(of: model.needsConsent) { _, presenting in
            if presenting { sliderEditingChanged(false) }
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
            Button(model.isPinned(app) ? L10n.text("Unpin App") : L10n.text("Pin App"), action: onTogglePin)
                .disabled(!app.controllable)
            Divider()
            Button(L10n.text("Reset Volume")) { model.resetVolume(app) }
                .disabled(!app.controllable || (preference.volume == 100 && !preference.muted))
            Button(L10n.text("Restore defaults")) { model.reset(app) }
                .disabled(!preference.customized || !app.controllable)
        }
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
            } else {
                Image(systemName: "app").resizable()
            }
        }
        .frame(width: 22, height: 22)
        .overlay(alignment: .bottomTrailing) {
            if audioStreamActive {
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
                    let current = Int(preference.volume.rounded())
                    volumeDraft = MixerVolumeDraft(appID: app.id, openingFocus: focusedControl.wrappedValue,
                                                   text: current.formatted(.number.grouping(.never)))
                } label: {
                    Text(percent)
                        .foregroundStyle(Color.primary)
                        .frame(maxWidth: .infinity, minHeight: 26, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .mixerHover()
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
        .font(.system(size: 12))
        .monospacedDigit()
        .lineLimit(1)
        .frame(width: compact ? 42 : 48, height: 26, alignment: .trailing)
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

    private var pinButton: some View {
        let pinned = model.isPinned(app)
        let title = pinned ? L10n.text("Unpin %@", app.name) : L10n.text("Pin %@", app.name)

        return Button(action: onTogglePin) {
            Image(systemName: pinned ? "pin.fill" : "pin")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(pinned ? Color.accentColor : .secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .focused(focusedControl, equals: .row(app.id, .pin))
        .disabled(!app.controllable)
        .mixerHover(enabled: app.controllable)
        .accessibilityLabel(title)
        .accessibilityValue(pinned ? L10n.text("Pinned") : L10n.text("Not pinned"))
        .help(title)
    }

    @ViewBuilder private func issueSlot(_ issue: MixerRowIssue?) -> some View {
        ZStack {
            if let issue {
                let summary = issueSummary(issue)
                Button {
                    issueOpenedFromKeyboardFocus = focusedControl.wrappedValue == issueFocus
                    issuePresented = true
                } label: {
                    Image(systemName: issueSymbol(issue))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.primary)
                        .frame(width: 24, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .mixerHover()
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
                MixerIssuePopover(title: issueSummary(issue), detail: issueDetail(issue),
                                  guidance: issueGuidance(issue), retry: retryAction(for: issue)) {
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

    private func issueSymbol(_ issue: MixerRowIssue) -> String {
        if case .status = issue { return "info.circle" }
        return "exclamationmark.circle"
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
            model.retry()
            dismissIssue(issueStillExists: model.rowIssue(for: app) != nil)
        }
    }

    private func issueDetail(_ issue: MixerRowIssue) -> String {
        switch issue {
        case .outputUnavailable:
            if model.routeNotice(for: app)?.display == .missingOutputHeld {
                return L10n.text("%@ is not in AppMixer’s current output list. AppMixer requested source mute.", outputLabel)
            }
            return L10n.text("%@ is not in AppMixer’s current output list.", outputLabel)
        case let .routingFailed(detail), let .safetyWarning(detail), let .status(detail):
            return detail
        }
    }

    private func outputMenu(issue: MixerRowIssue?) -> some View {
        let output = outputLabel
        let missing = model.isSelectedOutputUnavailable(for: app)
        let width: CGFloat = compact ? 80 : 108
        let titleWidth = width - (compact ? 22 : 29)
        let accessibilityOutput = missing ? L10n.text("%@ · unavailable", output) : output
        let notice = model.routeNotice(for: app)
        let safetyMessage = notice?.safetyMessage
        let status = safetyMessage ?? issue.map(issueSummary) ?? notice?.message ?? L10n.text("Checking…")
        let explanation: String
        if !preference.customized {
            explanation = L10n.text("Output: %1$@\n%2$@", accessibilityOutput, status)
        } else if preference.outputUID == nil {
            explanation = L10n.text("Following System: %1$@\n%2$@", accessibilityOutput, status)
        } else if case .outputUnavailable = issue, safetyMessage == nil {
            explanation = L10n.text("Selected Output: %@", accessibilityOutput)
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
            if missing {
                Text(L10n.text("%@ · unavailable", output))
            }
        } label: {
            Text(missing ? L10n.text("Unavailable") : shortOutputTitle(output, width: titleWidth))
                .lineLimit(1)
                .font(.system(size: compact && missing ? 10.5 : 11))
                .foregroundStyle(missing ? Color.secondary : Color.primary)
                .padding(.trailing, 17)
                .frame(width: width, height: 26, alignment: .leading)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .controlSize(.small)
        .menuIndicator(.hidden)
        .focused(focusedControl, equals: .row(app.id, .output))
        .frame(width: width, height: 26, alignment: .leading)
        .contentShape(Rectangle())
        .overlay(alignment: .trailing) {
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .semibold))
                .padding(.trailing, 3)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .disabled(!app.controllable)
        .mixerHover(enabled: app.controllable)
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

    private func shortOutputTitle(_ name: String, width: CGFloat) -> String {
        // The macOS menu renderer can size its title independently of the label frame.
        let font = [NSAttributedString.Key.font: NSFont.systemFont(ofSize: 11)]
        guard (name as NSString).size(withAttributes: font).width > width else { return name }
        var prefix = ""
        for character in name {
            let candidate = prefix + String(character)
            if ((candidate + "…") as NSString).size(withAttributes: font).width > width { break }
            prefix = candidate
        }
        return prefix.trimmingCharacters(in: .whitespaces) + "…"
    }
}

private struct MixerIssuePopover: View {
    let title: String
    let detail: String
    let guidance: String?
    let retry: (() -> Void)?
    let close: () -> Void
    @FocusState private var closeFocused: Bool

    init(title: String, detail: String, guidance: String? = nil, retry: (() -> Void)? = nil,
         close: @escaping () -> Void) {
        self.title = title
        self.detail = detail
        self.guidance = guidance
        self.retry = retry
        self.close = close
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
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
                    Button(L10n.text("Retry"), action: retry)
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
            Text(detail)
            if let guidance { Text(guidance) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension RouteNotice {
    var safetyMessage: String? {
        if case .safetyDetail = display { return message }
        return nil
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

        Window(L10n.text("Volume Scenes"), id: volumeScenesWindowID) {
            VolumeScenesView(model: model)
        }
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .windowResizability(.contentSize)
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
    var keys = MixerVolumeKeySequence()
    guard keys.accepts(appID: "old", key: "R", isRepeat: false),
          keys.accepts(appID: "old", key: "R", isRepeat: true),
          !keys.accepts(appID: "neighbor", key: "R", isRepeat: true),
          !keys.accepts(appID: "old", key: "L", isRepeat: true),
          keys.accepts(appID: "neighbor", key: "R", isRepeat: false) else { return 9 }
    keys.reset()
    guard !keys.accepts(appID: "neighbor", key: "R", isRepeat: true) else { return 10 }
    guard confirmedOutputUnavailable(uid: "headphones", inventoryKnown: true, containsUID: false),
          !confirmedOutputUnavailable(uid: "headphones", inventoryKnown: false, containsUID: false),
          !confirmedOutputUnavailable(uid: "headphones", inventoryKnown: true, containsUID: true),
          !confirmedOutputUnavailable(uid: nil, inventoryKnown: true, containsUID: false) else { return 11 }
    print("PANEL PASS: repeat target stays tied to key-down; known-empty and unknown inventories differ")
    print("MODEL PASS: follow system, explicit UID, disconnected wait (no speaker fallback), mute restoration, Codable roundtrip")
    return 0
}
