import Foundation

/// The status panel and speaker icon share output observation. An old SwiftUI tree may disappear after the next
/// panel is already open, so view teardown must never stop shared subscriptions.
@MainActor final class MixerPanelSession {
    let output: SystemOutputModel
    let input = SystemOutputModel(backend: HALSystemOutputBackend(direction: .input))
    private weak var owner: MixerModel?
    private var speakerVisible = false

    func setSpeakerVisible(_ visible: Bool) {
        speakerVisible = visible
        if owner == nil { observeWhileClosed() }
    }

    init(output: SystemOutputModel = SystemOutputModel()) {
        self.output = output
    }

    func open(for model: MixerModel) {
        if owner === model { return }
        if owner != nil { close() }
        owner = model
        model.setMeterPanelVisible(true)
        output.start()
    }

    func close() {
        input.setInputVisible(false)
        observeWhileClosed()
        owner?.setMeterPanelVisible(false)
        owner = nil
    }

    private func observeWhileClosed() {
        if speakerVisible { output.start(interactive: false) }
        else { output.stop() }
    }
}
