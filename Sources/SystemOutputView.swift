import AppKit
import SwiftUI

@MainActor struct SystemOutputView: View {
    @ObservedObject var model: SystemOutputModel
    @Binding var cancellationRevision: UInt
    let controlsEnabled: Bool

    var body: some View {
        let state = model.state
        let canAdjustOutput = controlsEnabled && !state.switchPending

        HStack(spacing: 8) {
            Text(L10n.text("System Output"))
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
                .fixedSize()
                .accessibilityAddTraits(.isHeader)

            outputMenu(state)

            Spacer(minLength: 4)

            Group {
                if let volume = state.volume {
                    SystemVolumeSlider(volume: volume, token: state.token, deviceName: state.deviceName,
                                       cancellationRevision: $cancellationRevision, enabled: canAdjustOutput) {
                        let accepted = model.setVolume($0, token: $1)
                        let state = model.state
                        return (accepted, state.token == $1 ? state.volume : nil)
                    }
                    .id(state.token)
                } else {
                    Text("—")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(L10n.text("System volume unavailable"))
                        .help(L10n.text("System volume unavailable"))
                }
            }
            .frame(width: 124, height: 24)

            muteButton(muted: state.muted, token: state.token, enabled: canAdjustOutput)
                .id(state.token)

            ZStack {
                if state.switchPending {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityLabel(L10n.text("Switching system output"))
                } else if state.writeFailed {
                    Image(systemName: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(L10n.text("Could not change system output."))
                        .help(L10n.text("Could not change system output."))
                }
            }
            .frame(width: 14, height: 24)
        }
        .padding(.horizontal, 12)
    }

    private func outputMenu(_ state: SystemOutputControlState) -> some View {
        let deviceName = state.deviceName ?? L10n.text("Default output unknown")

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
            }
        } label: {
            Text(deviceName)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 174, alignment: .leading)
        }
        .menuStyle(.borderlessButton)
        .controlSize(.small)
        .mixerHover(enabled: controlsEnabled && state.canSelectOutput && !state.switchPending)
        .disabled(!controlsEnabled || !state.canSelectOutput || state.switchPending)
        .accessibilityLabel(L10n.text("Choose system output"))
        .accessibilityValue(deviceName)
        .help(deviceName)
    }

    private func muteButton(muted: Bool?, token: SystemOutputToken?, enabled: Bool) -> some View {
        let label = if let muted {
            muted ? L10n.text("Unmute system output") : L10n.text("Mute system output")
        } else {
            L10n.text("System mute unavailable")
        }

        let renderedRevision = cancellationRevision
        return Button {
            guard enabled, renderedRevision == cancellationRevision, let muted, let token else { return }
            _ = model.setMute(!muted, token: token)
        } label: {
            Image(systemName: muted == true ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 11))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .mixerHover(enabled: enabled && muted != nil && token != nil)
        .disabled(!enabled || muted == nil || token == nil)
        .accessibilityLabel(label)
        .help(label)
    }
}

private typealias SystemVolumeSubmit = (Double, SystemOutputToken) -> (accepted: Bool, volume: Double?)

private struct SystemVolumeSlider: NSViewRepresentable {
    let volume: Double
    let token: SystemOutputToken?
    let deviceName: String?
    let cancellationRevision: Binding<UInt>
    let enabled: Bool
    let submit: SystemVolumeSubmit

    func makeNSView(context: Context) -> SystemVolumeControl {
        let slider = SystemVolumeControl()
        slider.minValue = 0
        slider.maxValue = 1
        slider.controlSize = .small
        slider.isContinuous = false
        slider.target = slider
        _ = slider.sendAction(on: .leftMouseUp)
        slider.action = #selector(SystemVolumeControl.valueChanged(_:))
        return slider
    }

    func updateNSView(_ slider: SystemVolumeControl, context: Context) {
        let label = deviceName.map { L10n.text("System volume for %@", $0) } ?? L10n.text("System volume")
        slider.setAccessibilityLabel(label)
        slider.update(volume: volume, token: token, cancellationRevision: cancellationRevision,
                      enabled: enabled, submit: submit)
    }

    static func dismantleNSView(_ slider: SystemVolumeControl, coordinator: ()) {
        slider.cancelInput()
        slider.clearHover()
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
    private var mouseCommitted = false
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
        layer?.cornerRadius = 5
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

    func cancelInput() {
        mouseToken = nil
        mouseCommitted = false
        heldKey = nil
    }

    override func mouseDown(with event: NSEvent) {
        guard canInteract, let deviceToken else { return }
        cancelInput()
        trackingMouse = true
        mouseToken = deviceToken
        defer {
            trackingMouse = false
            mouseToken = nil
            if !mouseCommitted { doubleValue = reportedVolume }
        }
        // NSSlider draws its own local value while tracking and sends its action on mouse-up.
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard let delta = volumeDelta(for: event) else {
            super.keyDown(with: event)
            return
        }
        guard canInteract, !trackingMouse, let deviceToken else { return }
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
        guard trackingMouse, let token = mouseToken else {
            doubleValue = reportedVolume
            return
        }
        mouseToken = nil
        mouseCommitted = commit(doubleValue, token: token)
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
        return commit(value, token: deviceToken)
    }

    private func commit(_ value: Double, token: SystemOutputToken) -> Bool {
        guard value.isFinite, canInteract, token == deviceToken, let submit else {
            doubleValue = reportedVolume
            return false
        }
        let normalized = min(1, max(0, value))
        guard normalized != reportedVolume else { return true }
        let result = submit(normalized, token)
        if token == deviceToken, let currentVolume = result.volume {
            reportedVolume = currentVolume
        }
        doubleValue = reportedVolume
        return result.accepted
    }
}
