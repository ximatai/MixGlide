import SwiftUI

let volumeScenesWindowID = "volume-scenes"

@MainActor struct VolumeScenesView: View {
    @ObservedObject var model: MixerModel
    var closeAction: (() -> Void)?
    @Environment(\.dismissWindow) private var dismissWindow
    @FocusState private var nameFocused: Bool
    @State private var page: Page = .library
    @State private var selectedSceneID: UUID?
    @State private var name = ""
    @State private var showAll = false
    @State private var query = ""
    @State private var selectedAppIDs: Set<String> = []
    @State private var notice: String?
    @State private var refreshRequired = false
    @State private var applying = false
    @State private var confirmingDelete = false

    private enum Page {
        case library
        case create
        case review(VolumeScene, VolumeScenePreview)
        case result(VolumeScenePreview)
    }

    private var selectedScene: VolumeScene? {
        model.volumeScenes.first { $0.id == selectedSceneID } ?? model.volumeScenes.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch page {
            case .library: library
            case .create: createScene
            case let .review(scene, preview): review(scene, preview: preview)
            case let .result(preview): result(preview)
            }
        }
        .padding(20)
        .frame(width: 460)
        .tint(model.appearance.themeColor.controlTint)
        .preferredColorScheme(model.appearance.palette.scheme)
        .disabled(applying)
        .onChange(of: model.volumeScenes.map(\.id), initial: true) { _, ids in
            if !ids.contains(where: { $0 == selectedSceneID }) { selectedSceneID = ids.first }
        }
        .alert(selectedScene.map { L10n.text("Delete “%@”?", $0.name) } ?? L10n.text("Delete Scene"),
               isPresented: $confirmingDelete, presenting: selectedScene) { scene in
            Button(L10n.text("Delete Scene"), role: .destructive) {
                model.deleteVolumeScene(scene.id)
                notice = nil
            }
            Button(L10n.text("Cancel"), role: .cancel) {}
        }
    }

    private var library: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.volumeScenes.isEmpty {
                Text(L10n.text("No saved volume scenes."))
            } else {
                Picker(L10n.text("Volume Scene"), selection: $selectedSceneID) {
                    ForEach(model.volumeScenes) { scene in
                        Text(sceneLabel(scene)).tag(Optional(scene.id))
                    }
                }
                .pickerStyle(.menu)
            }
            if model.volumeScenes.count >= VolumeScene.maxCount {
                Text(L10n.text("Scene limit reached. Delete a scene to save another."))
                    .foregroundStyle(.secondary)
            }
            if let notice { Text(notice).foregroundStyle(.secondary) }
            HStack {
                Button(L10n.text("New Scene…"), action: beginCreation)
                    .disabled(model.volumeScenes.count >= VolumeScene.maxCount)
                Button(L10n.text("Delete Scene")) { confirmingDelete = true }
                    .disabled(selectedScene == nil)
                Spacer()
                Button(L10n.text("Close"), action: closeWindow)
                    .keyboardShortcut(.cancelAction)
                Button(L10n.text("Preview Changes…")) {
                    if let selectedScene { refreshPreview(for: selectedScene.id) }
                }
                .disabled(selectedScene == nil)
            }
        }
    }

    private var createScene: some View {
        let list = model.sceneAppList
        let candidates = list.all
        let rows = list.rows(expanded: showAll, selected: selectedAppIDs, query: query)
        // Keep the window steady while typing, even for an empty result.
        let capacity = showAll ? candidates.count : rows.count
        let duplicateNames = duplicateNames(in: candidates.map(\.name))
        let candidateIDs = Set(candidates.map(\.id))
        let nameValid = VolumeScene.hasValidName(name)
        let nameAvailable = VolumeScene.canUseName(name, existing: model.volumeScenes)
        let nameAlreadyUsed = nameValid && !nameAvailable
        let canSave = nameAvailable
            && !selectedAppIDs.isEmpty && selectedAppIDs.isSubset(of: candidateIDs)
            && model.volumeScenes.count < VolumeScene.maxCount

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                heading(L10n.text("New Volume Scene"))
                Spacer()
                if showAll || !list.others.isEmpty {
                    Button(showAll ? L10n.text("Collapse") : L10n.text("Show All")) {
                        showAll.toggle()
                        query = ""
                    }
                    .buttonStyle(.link)
                }
            }
            TextField(L10n.text("Scene Name"), text: $name)
                .focused($nameFocused)
                .accessibilityLabel(L10n.text("Scene Name"))
            if nameAlreadyUsed {
                Text(L10n.text("A scene already has this name.")).foregroundStyle(.secondary)
            } else if !name.isEmpty && !nameValid {
                Text(L10n.text("Enter a valid scene name.")).foregroundStyle(.secondary)
            }
            if showAll {
                TextField(L10n.text("Search by app name or identifier"), text: $query)
                    .textFieldStyle(.roundedBorder)
            }
            if candidates.isEmpty {
                Text(L10n.text("No known apps or favorites to save."))
                    .foregroundStyle(.secondary)
            } else if !showAll && rows.isEmpty {
                Text(L10n.text("Choose Show All to browse other audio processes."))
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(rows) { app in
                            let title = appTitle(app.name, id: app.id, duplicateNames: duplicateNames)
                            let setting = currentSetting(app)
                            Toggle(isOn: selected(app.id)) {
                                HStack {
                                    Text(title).lineLimit(1).truncationMode(.middle).help(title)
                                    Spacer()
                                    Text(setting)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                            .toggleStyle(.checkbox)
                            .frame(height: 22)
                            .accessibilityLabel(L10n.text("%1$@: %2$@", title, setting))
                        }
                    }
                    .padding(.horizontal, 2)
                    .padding(.vertical, 4)
                }
                .frame(height: min(220, CGFloat(capacity) * 27 + 3))
                .overlay {
                    if rows.isEmpty { Text(L10n.text("No matching apps.")).foregroundStyle(.secondary) }
                }
            }
            if let notice { Text(notice).foregroundStyle(.secondary) }
            HStack {
                Button(L10n.text("Back"), action: showLibrary).keyboardShortcut(.cancelAction)
                Spacer()
                if !selectedAppIDs.isEmpty {
                    Text(L10n.text("%lld selected", Int64(selectedAppIDs.count))).foregroundStyle(.secondary)
                }
                Button(L10n.text("Save Scene")) {
                    if model.saveVolumeScene(name: name, appIDs: selectedAppIDs) {
                        selectedSceneID = model.volumeScenes.last?.id
                        showLibrary()
                    } else {
                        notice = L10n.text("Could not save the scene. Check the name and selected apps.")
                    }
                }
                .disabled(!canSave)
            }
        }
        .defaultFocus($nameFocused, true)
        .onChange(of: candidateIDs) { _, ids in
            if !selectedAppIDs.isSubset(of: ids) {
                selectedAppIDs.formIntersection(ids)
                notice = L10n.text("Some apps are no longer available. Review your selection.")
            }
        }
    }

    private func review(_ scene: VolumeScene, preview: VolumeScenePreview) -> some View {
        let current = model.previewVolumeScene(scene.id)
        let stale = !applying && (refreshRequired || current != preview)

        return VStack(alignment: .leading, spacing: 12) {
            heading(L10n.text("Preview “%@”", scene.name))
            if stale {
                Text(L10n.text("Settings changed. Refresh the preview, then confirm the new changes."))
                    .foregroundStyle(.secondary)
            } else if preview.changes.isEmpty {
                Text(L10n.text("No applicable changes."))
                    .foregroundStyle(.secondary)
            }
            planRows(preview, applied: false)
            HStack {
                Button(L10n.text("Back"), action: showLibrary).keyboardShortcut(.cancelAction)
                Spacer()
                if applying {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(L10n.text("Applying Scene…"))
                    Text(L10n.text("Applying Scene…"))
                        .accessibilityHidden(true)
                } else if stale {
                    Button(L10n.text("Refresh Preview")) { refreshPreview(for: scene.id) }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button(L10n.text("Apply Scene")) { apply(preview) }
                        .buttonStyle(.borderedProminent)
                        .disabled(preview.changes.isEmpty)
                }
            }
        }
    }

    private func result(_ preview: VolumeScenePreview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            heading(L10n.text("Volume settings updated"))
            planRows(preview, applied: true)
            HStack {
                Button(L10n.text("Back"), action: showLibrary)
                Spacer()
                Button(L10n.text("Close"), action: closeWindow).keyboardShortcut(.cancelAction)
            }
        }
    }

    private func planRows(_ preview: VolumeScenePreview, applied: Bool) -> some View {
        let duplicates = duplicateNames(in: preview.changes.map(\.name) + preview.skips.map(\.name))
        return ViewThatFits(in: .vertical) {
            planSections(preview, duplicateNames: duplicates, applied: applied)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView { planSections(preview, duplicateNames: duplicates, applied: applied) }
        }
        .frame(maxHeight: 264)
    }

    private func planSections(_ preview: VolumeScenePreview, duplicateNames: Set<String>, applied: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !preview.changes.isEmpty {
                heading(applied ? L10n.text("Updated Apps") : L10n.text("Apps to Change"))
                ForEach(preview.changes, id: \.id) { change in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(appTitle(change.name, id: change.id, duplicateNames: duplicateNames))
                            .fontWeight(.medium)
                        if change.beforeVolume != change.afterVolume {
                            Text(volumeChange(change, applied: applied))
                                .foregroundStyle(.secondary)
                        }
                        if change.beforeMuted != change.afterMuted {
                            Text(applied ? L10n.text("Muted") : L10n.text("Mute on apply"))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            if !preview.skips.isEmpty {
                heading(L10n.text("Skipped Apps"))
                ForEach(preview.skips, id: \.id) { skip in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(appTitle(skip.name, id: skip.id, duplicateNames: duplicateNames))
                            .fontWeight(.medium)
                        Text(skipReason(skip))
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
    }

    private func duplicateNames(in names: [String]) -> Set<String> {
        Set(Dictionary(grouping: names, by: { $0 }).filter { $0.value.count > 1 }.keys)
    }

    private func appTitle(_ name: String, id: String, duplicateNames: Set<String>) -> String {
        duplicateNames.contains(name) ? L10n.text("%1$@ (%2$@)", name, id) : name
    }

    private func currentSetting(_ app: VolumeSceneApp) -> String {
        let percent = scenePercent(app.volume)
        return app.muted ? L10n.text("%@ · muted", percent) : percent
    }

    private func sceneLabel(_ scene: VolumeScene) -> String {
        let sameName = model.volumeScenes.filter {
            $0.name.localizedCaseInsensitiveCompare(scene.name) == .orderedSame
        }
        guard sameName.count > 1, let index = sameName.firstIndex(where: { $0.id == scene.id }) else {
            return scene.name
        }
        return L10n.text("%1$@ (%2$lld)", scene.name, Int64(index + 1))
    }

    private func scenePercent(_ volume: Double) -> String {
        (volume / 100).formatted(.percent.precision(.fractionLength(0...3)))
    }

    private func volumeChange(_ change: VolumeSceneChange, applied: Bool) -> String {
        let before = scenePercent(change.beforeVolume)
        let after = scenePercent(change.afterVolume)
        if before == after { return applied ? L10n.text("Volume lowered") : L10n.text("Lower volume") }
        return L10n.text("Volume from %1$@ to %2$@", before, after)
    }

    private func skipReason(_ skip: VolumeSceneSkip) -> String {
        switch skip.reason {
        case .offline: L10n.text("No audio process was detected for this app.")
        case .unconfirmed: L10n.text("MixGlide has not confirmed audio processing for this app.")
        case .wouldIncrease: L10n.text("Would raise volume or unmute the app.")
        }
    }

    private func selected(_ id: String) -> Binding<Bool> {
        Binding(get: { selectedAppIDs.contains(id) }, set: { isSelected in
            if isSelected { selectedAppIDs.insert(id) } else { selectedAppIDs.remove(id) }
            notice = nil
        })
    }

    private func beginCreation() {
        name = ""
        selectedAppIDs = []
        showAll = false
        query = ""
        notice = nil
        page = .create
    }

    private func showLibrary() {
        notice = nil
        page = .library
    }

    private func closeWindow() {
        if let closeAction { closeAction() }
        else { dismissWindow(id: volumeScenesWindowID) }
    }

    private func refreshPreview(for id: UUID) {
        guard let scene = model.volumeScenes.first(where: { $0.id == id }),
              let preview = model.previewVolumeScene(id) else {
            sceneUnavailable()
            return
        }
        notice = nil
        refreshRequired = false
        page = .review(scene, preview)
    }

    private func apply(_ preview: VolumeScenePreview) {
        // A stale button action must not apply a newer plan that has not been shown.
        guard !applying, case let .review(_, displayed) = page, displayed == preview, !refreshRequired else { return }
        applying = true
        Task {
            defer { applying = false }
            switch await model.applyVolumeScene(preview) {
            case .applied: page = .result(preview)
            case .stale: refreshRequired = true
            case .unavailable: sceneUnavailable()
            }
        }
    }

    private func sceneUnavailable() {
        page = .library
        notice = L10n.text("This scene is no longer available.")
    }
}
