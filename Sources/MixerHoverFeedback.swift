import SwiftUI

enum MixerHoverStrength {
    case button, slider

    var opacity: Double { self == .button ? 0.10 : 0.08 }
}

private struct MixerHoverFeedback: ViewModifier {
    @Environment(\.isEnabled) private var environmentEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    let enabled: Bool
    let strength: MixerHoverStrength
    let circleDiameter: CGFloat?

    func body(content: Content) -> some View {
        content
            .background {
                let opacity = hovered && enabled && environmentEnabled ? strength.opacity : 0
                Group {
                    if let circleDiameter {
                        Circle().fill(Color.primary.opacity(opacity))
                            .frame(width: circleDiameter, height: circleDiameter)
                    } else {
                        Capsule().fill(.primary.opacity(opacity))
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovered)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .onHover { hovered = $0 }
            .onDisappear { hovered = false }
    }
}

extension View {
    func mixerHover(enabled: Bool = true, strength: MixerHoverStrength = .button,
                    circleDiameter: CGFloat? = nil) -> some View {
        modifier(MixerHoverFeedback(enabled: enabled, strength: strength, circleDiameter: circleDiameter))
    }
}
