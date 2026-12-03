import SwiftUI

enum MixerHoverStrength {
    case button, slider

    var opacity: Double { self == .button ? 0.15 : 0.09 }
}

private struct MixerHoverFeedback: ViewModifier {
    @Environment(\.isEnabled) private var environmentEnabled
    @State private var hovered = false
    let enabled: Bool
    let strength: MixerHoverStrength

    func body(content: Content) -> some View {
        content
            .background {
                if hovered && enabled && environmentEnabled {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(.primary.opacity(strength.opacity))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .onHover { hovered = $0 }
            .onDisappear { hovered = false }
    }
}

extension View {
    func mixerHover(enabled: Bool = true, strength: MixerHoverStrength = .button) -> some View {
        modifier(MixerHoverFeedback(enabled: enabled, strength: strength))
    }
}
