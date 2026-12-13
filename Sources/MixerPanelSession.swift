import Foundation

/// The status panel owns observation. An old SwiftUI tree may disappear after the next
/// panel is already open, so view teardown must never stop shared subscriptions.
@MainActor final class MixerPanelSession {
    let output: SystemOutputModel
    private weak var owner: MixerModel?

    init(output: SystemOutputModel = SystemOutputModel()) {
        self.output = output
    }

    func open(for model: MixerModel) {
        if owner === model { return }
        close()
        owner = model
        model.setMeterPanelVisible(true)
        output.start()
    }

    func close() {
        output.stop()
        owner?.setMeterPanelVisible(false)
        owner = nil
    }
}
