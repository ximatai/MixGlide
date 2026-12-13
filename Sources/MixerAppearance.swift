import SwiftUI

struct MixerAppearance: Equatable {
    enum Layout: String, CaseIterable { case classic, capsule }
    enum Palette: String, CaseIterable {
        case system, light, dark
        var scheme: ColorScheme? {
            switch self {
            case .system: nil
            case .light: .light
            case .dark: .dark
            }
        }
    }

    var layout: Layout = .capsule
    var palette: Palette = .system
    var showPercent = true
    var showSystemAudioProcesses = false
}

// Relative movement prevents a press on the high end from jumping to full volume.
// Clamp the anchor when hitting an edge so reversing immediately changes volume.
struct CapsuleAdjustment {
    private var value: Double
    private var translation = 0.0
    init(volume: Double) { value = volume }

    mutating func move(to x: Double, width: Double) -> Double {
        guard width.isFinite, width > 0, x.isFinite else { return value.rounded() }
        value = min(100, max(0, value + (x - translation) * 100 / width))
        translation = x
        return value.rounded()
    }
}

extension MixerAppearance.Layout {
    var panelWidth: CGFloat { self == .capsule ? 440 : 520 }
    var verticalInset: CGFloat { self == .capsule ? 10 : 14 }
    var rowHeight: CGFloat { self == .capsule ? 48 : 55 }
    var controlHeight: CGFloat { self == .capsule ? 40 : 47 }
}

/// The popover itself supplies its native shadow, pointer and background blur.
struct MixerSurface: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        let dark = scheme == .dark
        let top = dark ? Color(red: 0.145, green: 0.175, blue: 0.24) : Color(red: 0.994, green: 0.994, blue: 1)
        let bottom = dark ? Color(red: 0.075, green: 0.09, blue: 0.135) : Color(red: 0.945, green: 0.955, blue: 0.985)
        LinearGradient(colors: [top, bottom], startPoint: .topLeading, endPoint: .bottomTrailing)
            .opacity(opaque ? 1 : (dark ? 0.65 : 0.76))
            .background(.ultraThinMaterial)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct CapsuleRail: View {
    let fraction: CGFloat
    let muted: Bool
    let hovered: Bool
    let selected: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let dark = scheme == .dark
        let strong = contrast == .increased
        let shape = Capsule(style: .circular)
        let edge = dark ? Color.white : Color.black
        let fill = dark ? Color.white : Color(red: 0.23, green: 0.30, blue: 0.44)
        GeometryReader { g in
            shape.fill(dark ? Color.white.opacity(0.075) : Color.white.opacity(0.60))
                .overlay {
                    // A rounded trailing edge echoes the icon while the outer
                    // clip keeps even a 1% fill at its true width.
                    shape.fill(LinearGradient(colors: [fill.opacity(dark ? 0.20 : 0.21), fill.opacity(0.14)],
                                              startPoint: .top, endPoint: .bottom))
                        .frame(width: g.size.width * min(1, max(0, fraction)))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .clipShape(shape)
                        .opacity(muted ? 0 : 1)
                }
                .overlay {
                    shape.strokeBorder(LinearGradient(
                        colors: [edge.opacity(dark ? 0.13 : 0.09), edge.opacity(dark ? 0.045 : 0.05)],
                        startPoint: .top, endPoint: .bottom), lineWidth: 0.85)
                }
                .overlay {
                    shape.strokeBorder(edge, lineWidth: 1)
                        .opacity(strong ? 0.52 : hovered ? 0.24 : 0)
                }
                .overlay {
                    shape.fill(edge.opacity(selected && !hovered ? 0.07 : 0))
                }
        }
    }
}

/// Drawing only. The native step slider owns tracking, keyboard and VoiceOver.
struct ClassicRail: View {
    let fraction: CGFloat
    let muted: Bool
    let focused: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        GeometryReader { g in
            let diameter: CGFloat = 17
            let position = diameter / 2 + max(0, g.size.width - diameter) * fraction
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(contrast == .increased ? 0.28 : 0.12))
                    .frame(height: 4)
                    .overlay(alignment: .leading) {
                        Capsule().fill(muted ? Color.secondary : Color.accentColor)
                            .frame(width: position)
                    }
                Circle().fill(.white)
                    .frame(width: diameter, height: diameter)
                    .overlay(Circle().strokeBorder(.black.opacity(0.12), lineWidth: 0.6))
                    .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.24), radius: 2, y: 1)
                    .offset(x: position - diameter / 2)
            }
            .frame(height: g.size.height)
        }
        .overlay {
            if focused { RoundedRectangle(cornerRadius: 7).strokeBorder(Color.accentColor, lineWidth: 1.5) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
