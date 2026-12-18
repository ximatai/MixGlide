import AppKit
import SwiftUI

@MainActor struct SystemOutputView: View {
    @Environment(\.mixerRamp) private var ramp
    @ObservedObject var model: SystemOutputModel
    @Binding var cancellationRevision: UInt
    let controlsEnabled: Bool
    var slim = false
    var input = false
    var softwareOutput: SoftwareOutputState? = nil
    var savedVolumes: [String: SoftwareVolumePreference] = [:]
    var canOfferSoftware: (String) -> Bool = { _ in false }
    var enableSoftware: (String) -> Void = { _ in }
    var disableSoftware: (SystemOutputToken) -> Void = { _ in }
    var changeSoftware: (SystemOutputChange, SystemOutputToken) -> Void = { _, _ in }
    @State private var offerHovered = false
    @State private var promptUID: String?
    @State private var showingOutputIssue = false
    @State private var confirmDisable: SystemOutputToken?
    @State private var showingDisableConfirmation = false

    var body: some View {
        let state = model.state
        let software = softwareOutput.flatMap { $0.uid == state.defaultUID ? $0 : nil }
        let failedRelease: String? = {
            if case let .releaseUnconfirmed(message) = softwareOutput?.phase { return message }
            return nil
        }()
        let eligible = state.defaultUID.flatMap { uid in
            failedRelease == nil && state.volume == nil && canOfferSoftware(uid) ? uid : nil
        }
        VStack(alignment: .leading, spacing: 4) {
            outputControls(state, software: software, enabled: controlsEnabled && !state.switchPending,
                           eligible: eligible)
            if let warning = failedRelease ?? (software?.interruptedAttenuation == true
                ? L10n.text("Software volume stopped. The original output level may resume.") : nil) {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 2)
        .onChange(of: state.defaultUID) { _, _ in
            promptUID = nil
            confirmDisable = nil
            showingDisableConfirmation = false
        }
        .popover(isPresented: Binding(get: { promptUID != nil }, set: { if !$0 { promptUID = nil } }),
                 arrowEdge: .bottom) {
            if let uid = promptUID, uid == state.defaultUID {
                enablePrompt(uid: uid, name: state.deviceName ?? uid, software: software, eligible: eligible == uid)
            }
        }
        .alert(L10n.text("Turn off software volume?"), isPresented: $showingDisableConfirmation,
               presenting: confirmDisable) { token in
            Button(L10n.text("Turn Off Software Volume"), role: .destructive) {
                disableSoftware(token)
                confirmDisable = nil
            }
            Button(L10n.text("Cancel"), role: .cancel) { confirmDisable = nil }
        } message: { _ in
            Text(L10n.text("Audio may return to its original volume on this device."))
        }
    }

    private func outputControls(_ state: SystemOutputControlState, software: SoftwareOutputState?, enabled: Bool, eligible: String?) -> some View {
        let active = software?.phase == .active ? software : nil
        return HStack(spacing: 8) {
            outputMenu(state, software: software, eligible: eligible)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let software, software.phase == .checking {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(L10n.text("Verifying volume")).font(.caption).lineLimit(1).minimumScaleFactor(0.85)
                    Button(L10n.text("Cancel")) { disableSoftware(software.token) }
                        .buttonStyle(.plain).font(.caption).foregroundStyle(ramp.accent)
                        .fixedSize().frame(height: 24).accessibilityLabel(L10n.text("Cancel volume verification"))
                }
                .foregroundStyle(.secondary)
                .frame(width: controlWidth, height: 26, alignment: .trailing)
                .help(L10n.text("Play audio from an app without individual adjustments on this output."))
            } else if let software, case .needsPlayback(let requirement) = software.phase, state.volume == nil {
                Button { promptUID = software.uid } label: {
                    HStack(spacing: 5) {
                        Text(requirement == .anotherApp ? L10n.text("Try another app") : L10n.text("No signal"))
                            .lineLimit(1).minimumScaleFactor(0.85)
                        Image(systemName: "info.circle")
                    }
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(width: controlWidth, height: 26, alignment: .trailing)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).allowsWindowActivationEvents(true)
                .help(playbackHint(requirement)).accessibilityHint(playbackHint(requirement))
                .disabled(!enabled)
            } else if let software, case .unavailable(let message) = software.phase, state.volume == nil {
                Button { promptUID = software.uid } label: {
                    Label(L10n.text("Retry"), systemImage: "exclamationmark.circle")
                        .font(.callout).foregroundStyle(.orange)
                        .frame(width: controlWidth, height: 26, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).allowsWindowActivationEvents(true).help(message).accessibilityHint(message)
                .disabled(!enabled)
            } else if let uid = eligible, active == nil, state.muted == nil {
                volumeOffer(uid: uid, enabled: enabled)
            } else {
                let software = active
                Group {
                    if let volume = software?.volume ?? state.volume {
                        let token = software?.token ?? state.token
                        SystemVolumeSlider(volume: volume, token: token, deviceName: state.deviceName, software: software != nil, input: input,
                                           cancellationRevision: $cancellationRevision, enabled: enabled,
                                           pendingLevel: { id, token in model.pendingVolume(for: id, token: token) },
                                           finishDrag: { id, token in
                                               if software == nil { model.finishVolumeDrag(id, token: token) }
                                           }) { value, target, dragID in
                            if software != nil {
                                changeSoftware(.volume(value), target)
                                return (true, nil)
                            }
                            let accepted = model.setVolume(value, token: target, dragID: dragID)
                            let state = model.state
                            return (accepted, state.token == target ? state.volume : nil)
                        }
                        .id(token)
                    } else {
                        Text(verbatim: "—")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(input ? L10n.text("Input volume unavailable") : L10n.text("System volume unavailable"))
                            .help(input ? L10n.text("Input volume unavailable") : L10n.text("System volume unavailable"))
                    }
                }
                .frame(width: slim ? 104 : 124, height: 24)

                muteButton(muted: software?.muted ?? state.muted, token: software?.token ?? state.token, enabled: enabled) { muted, token in
                    if software != nil { changeSoftware(.mute(muted), token) }
                    else { model.pressMuteButton(target: muted, token: token) }
                }
                .id(software?.token ?? state.token)
                .overlay(alignment: .bottomTrailing) {
                    if software != nil {
                        Circle().fill(ramp.accent).frame(width: 4, height: 4).padding(3)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
            }

            ZStack {
                if state.switchPending {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityLabel(input ? L10n.text("Switching system input") : L10n.text("Switching system output"))
                } else if let issue = state.issue {
                    let detail = outputIssueDetail(issue)
                    Button { showingOutputIssue = true } label: {
                        Image(systemName: "exclamationmark.circle")
                            .frame(width: 18, height: 24)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(detail)
                    .help(detail)
                    .popover(isPresented: $showingOutputIssue, arrowEdge: .bottom) {
                        Text(detail).fixedSize(horizontal: false, vertical: true)
                            .frame(width: 220, alignment: .leading).padding(12)
                    }
                }
            }
            .frame(width: state.switchPending || state.issue != nil ? 18 : 0, height: 24)
            .onChange(of: state.issue) { _, _ in showingOutputIssue = false }
            .onChange(of: state.defaultUID) { _, _ in showingOutputIssue = false }
        }
    }

    private func outputIssueDetail(_ issue: SystemOutputIssue) -> String {
        if input { return L10n.text("Could not confirm the microphone change. Check Sound in System Settings.") }
        return switch issue {
        case .selectionFailed: L10n.text("Could not change system output.")
        case .volumeWriteFailed: L10n.text("The output device rejected the volume change.")
        case .volumeUnconfirmed: L10n.text("The device reported a different volume from the one requested.")
        case .muteWriteFailed: L10n.text("The output device rejected the mute change.")
        }
    }

    private var controlWidth: CGFloat { slim ? 138 : 158 }

    private func requestEnable(_ uid: String) {
        guard controlsEnabled, model.state.defaultUID == uid, !model.state.switchPending,
              model.state.volume == nil, canOfferSoftware(uid) else { return }
        if savedVolumes[uid] == nil { promptUID = uid }
        else { enableSoftware(uid) }
    }

    private func volumeOffer(uid: String, enabled: Bool) -> some View {
        let saved = savedVolumes[uid]
        let label = saved?.resume == true ? L10n.text("Resume volume control") : L10n.text("Enable Software Volume")
        let hint = saved.map { $0.muted ? L10n.text("Resume muted") : L10n.text("Resume at %@", L10n.percent($0.volume * 100)) }
            ?? L10n.text("This output has no native volume control.")
        return Button { requestEnable(uid) } label: {
            HStack(spacing: 8) {
                if saved?.resume == true {
                    Text(hint).font(.caption).lineLimit(1).minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                } else {
                    Capsule().strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .frame(height: 5).opacity(offerHovered ? 0.85 : 0.5)
                }
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: 12))
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: "plus.circle.fill").font(.system(size: 10, weight: .bold))
                            .background(.background, in: Circle()).offset(x: 6, y: -6)
                    }
                    .frame(width: 26, height: 26)
            }
            .frame(width: controlWidth, height: 26)
            .foregroundStyle(offerHovered ? Color.primary : Color.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).allowsWindowActivationEvents(true)
        .disabled(!enabled)
        .help(label + " · " + hint).accessibilityLabel(label).accessibilityHint(hint)
        .onHover { offerHovered = $0 }.onDisappear { offerHovered = false }
    }

    private func playbackHint(_ requirement: SoftwareOutputState.PlaybackRequirement) -> String {
        switch requirement {
        case .anotherApp:
            L10n.text("Apps with individual adjustments can't verify software volume. Play audio on this output from another app with its default settings, then retry.")
        case .noSignal:
            L10n.text("No audio was detected. Play audio on this output from an app with its default settings, then retry. If this keeps happening, check System Audio Recording permission.")
        }
    }

    private func enablePrompt(uid: String, name: String, software: SoftwareOutputState?, eligible: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(name).font(.headline).lineLimit(2)
            if case let .needsPlayback(requirement) = software?.phase {
                Text(playbackHint(requirement))
            } else if case let .unavailable(message) = software?.phase {
                Text(message)
            } else {
                Text(L10n.text("This device has no system volume slider. MixGlide can adjust playback using System Audio Recording permission."))
                Text(L10n.text("Play audio from an app without individual adjustments on this output."))
            }
            Text(L10n.text("Turning off software volume may restore full volume."))
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L10n.text("Cancel")) { promptUID = nil }
                Button(software == nil ? L10n.text("Enable Software Volume") : L10n.text("Retry")) {
                    guard model.state.defaultUID == uid, !model.state.switchPending, canOfferSoftware(uid) else { return }
                    promptUID = nil
                    enableSoftware(uid)
                }
                .disabled(!eligible || model.state.switchPending || !controlsEnabled)
                .buttonStyle(.borderedProminent)
            }
        }
        .font(.callout).fixedSize(horizontal: false, vertical: true)
        .frame(width: 270).padding(14)
    }

    @ViewBuilder private func softwareMenu(_ software: SoftwareOutputState?, eligible: String?) -> some View {
        if let software, software.phase == .active {
            Button {
                if software.returningToOriginalVolumeMayBeLouder {
                    confirmDisable = software.token
                    showingDisableConfirmation = true
                } else { disableSoftware(software.token) }
            } label: {
                Label(L10n.text("Software Volume"), systemImage: "checkmark")
            }
            .accessibilityLabel(L10n.text("Turn Off Software Volume"))
        } else if let software, software.phase == .checking {
            Button(L10n.text("Cancel volume verification")) { disableSoftware(software.token) }
        } else if let uid = eligible {
            Button(L10n.text("Enable Software Volume")) {
                if software != nil { promptUID = uid } else { requestEnable(uid) }
            }
        }
    }

    private func outputMenu(_ state: SystemOutputControlState, software: SoftwareOutputState?, eligible: String?) -> some View {
        let hasSoftwareAction = eligible != nil || software?.phase == .active || software?.phase == .checking
        let menuEnabled = controlsEnabled && !state.switchPending && (state.canSelectOutput || hasSoftwareAction)
        let deviceName = state.deviceName ?? (input ? L10n.text("No system input") : L10n.text("Default output unknown"))

        var devices = state.outputDevices
        if let uid = state.defaultUID, let name = state.deviceName, !devices.contains(where: { $0.uid == uid }) {
            devices.insert(SystemOutputOption(uid: uid, name: name), at: 0)
        }
        let duplicateNames = Set(Dictionary(grouping: devices, by: \.name)
            .filter { $0.value.count > 1 }.keys)

        return Menu {
            ForEach(devices) { device in
                let isCurrent = state.defaultUID == device.uid
                let title = duplicateNames.contains(device.name)
                    ? L10n.text("%1$@ (%2$@)", device.name, device.uid) : device.name
                Button {
                    guard controlsEnabled, let token = state.selectionToken else { return }
                    model.selectOutput(uid: device.uid, expectedToken: token)
                } label: {
                    if isCurrent {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(title)
                    }
                }
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                .disabled(!state.canSelectOutput)
            }
            if hasSoftwareAction {
                Divider()
                softwareMenu(software, eligible: eligible)
            }
        } label: {
            HStack(spacing: 7) {
                Text(deviceName)
                    .font(.system(size: 15, weight: .medium))
                    .lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .medium))
                    .fixedSize().accessibilityHidden(true)
            }
            .padding(.horizontal, 9)
            .frame(minHeight: 30)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .allowsWindowActivationEvents(true)
        .mixerHover(enabled: menuEnabled)
        .disabled(!menuEnabled)
        .accessibilityLabel(input ? L10n.text("Choose system input") : L10n.text("Choose system output"))
        .accessibilityValue(deviceName)
        .help(deviceName)
    }

    private func muteButton(muted: Bool?, token: SystemOutputToken?, enabled: Bool,
                            change: @escaping (Bool, SystemOutputToken) -> Void) -> some View {
        let label = if input {
            if let muted {
                muted ? L10n.text("Unmute system microphone") : L10n.text("Mute system microphone")
            } else {
                model.state.muteUnsupported ? L10n.text("This input does not support device mute") : L10n.text("Microphone unavailable")
            }
        } else if let muted {
            muted ? L10n.text("Unmute system output") : L10n.text("Mute system output")
        } else {
            L10n.text("System mute unavailable")
        }

        let renderedRevision = cancellationRevision
        return Button {
            guard enabled, renderedRevision == cancellationRevision, let muted, let token else { return }
            change(!muted, token)
        } label: {
            Image(systemName: input ? (muted == true ? "mic.slash.fill" : "mic.fill")
                                    : (muted == true ? "speaker.slash.fill" : "speaker.wave.2.fill"))
                .font(.system(size: 13, weight: .medium))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .tint(muted == true ? (input ? Color.orange : Color.secondary) : ramp.overrideColor)
        .mixerHover(enabled: enabled && muted != nil && token != nil)
        .disabled(!enabled || muted == nil || token == nil)
        .accessibilityLabel(label)
        .help(label)
    }
}

private typealias SystemVolumeSubmit = (Double, SystemOutputToken, UUID?) -> (accepted: Bool, volume: Double?)

private struct SystemVolumeSlider: NSViewRepresentable {
    let volume: Double
    let token: SystemOutputToken?
    let deviceName: String?
    var software = false
    var input = false
    let cancellationRevision: Binding<UInt>
    let enabled: Bool
    let pendingLevel: (UUID, SystemOutputToken) -> Double?
    let finishDrag: (UUID, SystemOutputToken) -> Void
    let submit: SystemVolumeSubmit

    func makeNSView(context: Context) -> SystemVolumeControl {
        let slider = SystemVolumeControl()
        slider.minValue = 0
        slider.maxValue = 1
        slider.controlSize = .small
        slider.isContinuous = true
        slider.target = slider
        slider.action = #selector(SystemVolumeControl.valueChanged(_:))
        return slider
    }

    func updateNSView(_ slider: SystemVolumeControl, context: Context) {
        let label = input ? L10n.text("Input volume for %@", deviceName ?? "")
            : deviceName.map { L10n.text("System volume for %@", $0) } ?? L10n.text("System volume")
        let description = software ? label + " · " + L10n.text("Software Volume") : label
        slider.trackFillColor = context.environment.mixerRamp.overrideColor.map { NSColor($0) }
        slider.pendingLevel = pendingLevel
        slider.finishDrag = finishDrag
        slider.setAccessibilityLabel(description)
        slider.toolTip = description
        slider.update(volume: volume, token: token, cancellationRevision: cancellationRevision,
                      enabled: enabled, submit: submit)
    }

    static func dismantleNSView(_ slider: SystemVolumeControl, coordinator: ()) {
        slider.cancelInput()
        slider.clearHover()
        slider.pendingLevel = nil
        slider.finishDrag = nil
        slider.submit = nil
    }
}

private final class SystemVolumeControl: NSSlider {
    private static let volumeStep = 0.05
    private var hoverArea: NSTrackingArea?
    private var hovering = false
    private var deviceToken: SystemOutputToken?
    private var reportedVolume: Double = 0
    private var cancellationRevision: UInt = 0
    private var liveCancellationRevision: Binding<UInt>?
    private var trackingMouse = false
    private var mouseToken: SystemOutputToken?
    private var dragID = UUID()
    private var lastSubmitted: Double?
    private var nextWrite: TimeInterval = 0
    private var trailingWrite: Timer?
    var finishDrag: ((UUID, SystemOutputToken) -> Void)?
    var pendingLevel: ((UUID, SystemOutputToken) -> Double?)?
    private var wheel = VolumeWheelDelta()
    private var wheelID: UUID?
    private var wheelTimeout: Task<Void, Never>?
    private var heldKey: (code: UInt16, token: SystemOutputToken)?
    var submit: SystemVolumeSubmit?

    private var canInteract: Bool {
        isEnabled && liveCancellationRevision?.wrappedValue == cancellationRevision
            && window?.isKeyWindow == true && window?.isVisible == true
    }

    override func updateTrackingAreas() {
        if let hoverArea { removeTrackingArea(hoverArea) }
        super.updateTrackingAreas()
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = canInteract
        redrawHover()
        super.mouseEntered(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        clearHover()
        super.mouseExited(with: event)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        redrawHover()
    }

    func clearHover() {
        hovering = false
        redrawHover()
    }

    private func redrawHover() {
        if !hovering || !canInteract {
            layer?.backgroundColor = nil
            return
        }
        wantsLayer = true
        layer?.cornerRadius = bounds.height / 2
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        layer?.backgroundColor = NSColor(white: dark ? 1 : 0, alpha: MixerHoverStrength.slider.opacity).cgColor
    }

    func update(volume: Double, token: SystemOutputToken?, cancellationRevision: Binding<UInt>, enabled: Bool,
                submit: @escaping SystemVolumeSubmit) {
        let revision = cancellationRevision.wrappedValue
        if deviceToken != token || self.cancellationRevision != revision || !enabled {
            cancelInput()
        }
        deviceToken = token
        reportedVolume = volume
        self.cancellationRevision = revision
        liveCancellationRevision = cancellationRevision
        self.submit = submit
        isEnabled = enabled && token != nil
        if !canInteract { clearHover() }
        if !trackingMouse { doubleValue = reportedVolume }
    }

    override func scrollWheel(with event: NSEvent) {
        guard canInteract, !trackingMouse, let token = deviceToken,
              window?.attachedSheet == nil, NSEvent.pressedMouseButtons == 0,
              VolumeWheelDelta.unmodified(event) else {
            endWheel(confirm: false)
            nextResponder?.scrollWheel(with: event)
            return
        }
        if VolumeWheelDelta.ended(event) {
            endWheel(confirm: true)
            return
        }
        if event.phase.contains(.began) { endWheel(confirm: true) }
        // A trackpad gesture cannot migrate from another slider or device.
        if event.phase.contains(.changed), wheelID == nil { return }
        let id = wheelID ?? UUID()
        wheelID = id
        wheelTimeout?.cancel()
        wheelTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            self?.endWheel(confirm: true)
        }
        let delta = Double(wheel.change(for: event)) / 100
        guard delta != 0 else { return }
        let current = pendingLevel?(id, token) ?? reportedVolume
        let next = min(1, max(0, current + delta))
        guard next != current else { return }
        if !commit(next, token: token, wheelGesture: id) { endWheel(confirm: false) }
    }

    private func endWheel(confirm: Bool) {
        wheelTimeout?.cancel()
        wheelTimeout = nil
        let id = wheelID
        wheelID = nil
        wheel = VolumeWheelDelta()
        if confirm, canInteract, let id, let token = deviceToken { finishDrag?(id, token) }
    }

    func cancelInput() {
        endWheel(confirm: false)
        mouseToken = nil
        trailingWrite?.invalidate()
        trailingWrite = nil
        lastSubmitted = nil
        nextWrite = 0
        heldKey = nil
    }

    override func mouseDown(with event: NSEvent) {
        trackVolume { super.mouseDown(with: event) }
    }

    fileprivate func trackVolume(_ track: () -> Void) {
        guard canInteract, let deviceToken else { return }
        cancelInput()
        trackingMouse = true
        mouseToken = deviceToken
        dragID = UUID()
        track()
        // Flush the final position even when mouse-up falls between throttled writes.
        if let token = mouseToken, token == self.deviceToken, canInteract {
            submitDragPosition()
            if mouseToken == token, canInteract { finishDrag?(dragID, token) }
        }
        trackingMouse = false
        cancelInput()
        doubleValue = reportedVolume
    }

    override func keyDown(with event: NSEvent) {
        guard let delta = volumeDelta(for: event) else {
            super.keyDown(with: event)
            return
        }
        guard canInteract, !trackingMouse, let deviceToken else { return }
        endWheel(confirm: false)
        if event.isARepeat {
            guard let heldKey, heldKey.code == event.keyCode, heldKey.token == deviceToken else { return }
        } else {
            heldKey = (event.keyCode, deviceToken)
        }
        _ = commit(doubleValue + delta, token: deviceToken)
    }

    private func volumeDelta(for event: NSEvent) -> Double? {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.numericPad, .function, .capsLock])
        guard modifiers.isEmpty else { return nil }
        switch event.charactersIgnoringModifiers?.utf16.first {
        case UInt16(NSLeftArrowFunctionKey), UInt16(NSDownArrowFunctionKey): return -Self.volumeStep
        case UInt16(NSRightArrowFunctionKey), UInt16(NSUpArrowFunctionKey): return Self.volumeStep
        default: return nil
        }
    }

    override func keyUp(with event: NSEvent) {
        if heldKey?.code == event.keyCode { heldKey = nil }
        super.keyUp(with: event)
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        cancelInput()
        return true
    }

    @objc func valueChanged(_ sender: NSSlider) {
        guard trackingMouse, mouseToken != nil, canInteract else { cancelInput(); return }
        let delay = nextWrite - ProcessInfo.processInfo.systemUptime
        if delay <= 0 {
            submitDragPosition()
        } else if trailingWrite == nil {
            // NSSlider tracks in a nested run loop. Keep just the latest position,
            // including when the pointer stops moving while the button stays down.
            let timer = Timer(fire: Date(timeIntervalSinceNow: delay), interval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.submitDragPosition() }
            }
            trailingWrite = timer
            RunLoop.main.add(timer, forMode: .eventTracking)
        }
    }

    private func submitDragPosition() {
        trailingWrite?.invalidate()
        trailingWrite = nil
        guard let token = mouseToken, token == deviceToken, canInteract else { cancelInput(); return }
        let value = doubleValue
        guard value != (lastSubmitted ?? reportedVolume) else { return }
        lastSubmitted = value
        nextWrite = ProcessInfo.processInfo.systemUptime + 1.0 / 30
        _ = commit(value, token: token)
    }

    override func accessibilityValueDescription() -> String? {
        doubleValue.formatted(.percent.precision(.fractionLength(0)))
    }

    override func accessibilityPerformIncrement() -> Bool {
        adjustAccessibilityValue(to: doubleValue + Self.volumeStep)
    }

    override func accessibilityPerformDecrement() -> Bool {
        adjustAccessibilityValue(to: doubleValue - Self.volumeStep)
    }

    override func setAccessibilityValue(_ accessibilityValue: Any?) {
        guard let number = accessibilityValue as? NSNumber else { return }
        _ = adjustAccessibilityValue(to: number.doubleValue)
    }

    private func adjustAccessibilityValue(to value: Double) -> Bool {
        guard !trackingMouse, let deviceToken else { return false }
        endWheel(confirm: false)
        return commit(value, token: deviceToken)
    }

    private func commit(_ value: Double, token: SystemOutputToken, wheelGesture: UUID? = nil) -> Bool {
        guard value.isFinite, canInteract, token == deviceToken, let submit else {
            doubleValue = reportedVolume
            return false
        }
        let normalized = min(1, max(0, value))
        guard trackingMouse || wheelGesture != nil || normalized != reportedVolume else { return true }
        let result = submit(normalized, token, trackingMouse ? dragID : wheelGesture)
        if token == deviceToken {
            if let currentVolume = result.volume {
                reportedVolume = currentVolume
            } else if result.accepted {
                // Software gain is applied asynchronously by the audio controller.
                reportedVolume = normalized
            }
        }
        if !trackingMouse { doubleValue = reportedVolume }
        return result.accepted
    }
}
