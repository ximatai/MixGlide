import SwiftUI

struct MixerAppearance: Equatable {
    enum Layout: String, CaseIterable { case classic, capsule }
    enum MeterStyle: String, CaseIterable {
        case gradient, outline, waveform, glow

        var title: String {
            switch self {
            case .gradient: L10n.text("Bottom Gradient")
            case .outline: L10n.text("Glowing Outline")
            case .waveform: L10n.text("Waveform")
            case .glow: L10n.text("Soft Glow")
            }
        }
    }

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
    var meterStyle: MeterStyle = .gradient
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

/// The status panel supplies the shadow and pointer.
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

struct MeterStylePicker: View {
    @Binding var selection: MixerAppearance.MeterStyle

    var body: some View {
        Picker(L10n.text("Level Style"), selection: $selection) {
            ForEach(MixerAppearance.MeterStyle.allCases, id: \.self) { style in
                Text(style.title).tag(style)
            }
        }
        .pickerStyle(.menu)
    }
}

enum MeterScale {
    static func level(_ peak: Float) -> CGFloat {
        guard peak.isFinite else { return 0 }
        return CGFloat(min(1, max(0, 1 + log10(max(peak, 0.001)) / 3)))
    }
}

/// Frame-rate independent response. Band levels already have a logarithmic scale.
struct MeterLights {
    struct Column {
        var height: CGFloat = 0
        var cap: CGFloat = 0
        private var age: TimeInterval = 0

        mutating func update(_ target: CGFloat, elapsed dt: TimeInterval, reduceMotion: Bool, style: MixerAppearance.MeterStyle?) {
            if reduceMotion {
                height = target
            } else if let response = style?.smoothing {
                let duration = target > height ? response.attack : response.release
                height += (target - height) * (1 - exp(-log(10.0) * dt / duration))
                // Settle sub-pixel tails so idle rows stop requesting frames.
                if abs(target - height) < 0.005 { height = target }
            } else if target > height {
                height = min(target, height + dt / 0.03)
            } else {
                height = max(target, height - dt / 0.25)
            }
            if reduceMotion || (style != nil && style != .waveform) || height >= cap {
                cap = height
                age = 0
            } else {
                let before = max(0, age - 0.18)
                age += dt
                let after = max(0, age - 0.18)
                cap = max(height, cap - 8 * (after * after - before * before))
            }
        }
    }

    private let style: MixerAppearance.MeterStyle?
    private(set) var columns: [Column]

    init(style: MixerAppearance.MeterStyle? = .waveform) {
        self.style = style
        columns = Array(repeating: Column(), count: style?.regionCount ?? 1)
    }

    /// Return whether another frame is needed without additional audio input.
    @discardableResult
    mutating func update(_ bands: [Float], elapsed: TimeInterval, reduceMotion: Bool = false) -> Bool {
        var moving = false
        for i in columns.indices {
            let value = i < bands.count && bands[i].isFinite ? CGFloat(bands[i]) : 0
            let target = min(1, max(0, value))
            columns[i].update(target, elapsed: max(0, elapsed), reduceMotion: reduceMotion, style: style)
            if columns[i].cap != target || columns[i].height != target { moving = true }
        }
        return moving
    }

    /// Static sample bands for the layout thumbnail and offline UI fixtures.
    static func previewBands(_ scale: Float) -> [Float] {
        let outline: [Float] = [0.35, 0.72, 0.46, 0.88, 0.57, 0.40, 0.64, 0.43, 0.22, 0.49, 0.16, 0.26]
        return (0..<SpectrumLayout.bandCount).map { i in
            let a = outline[i / 5], b = outline[min(i / 5 + 1, outline.count - 1)]
            return scale * (a + (b - a) * Float(i % 5) / 5)
        }
    }
}

struct MeterWaveform: View {
    let lights: MeterLights
    let foreground: [CGRect]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let tint = scheme == .dark ? Color(red: 0.23, green: 0.89, blue: 0.8)
                                   : Color(red: 0, green: 0.50, blue: 0.46)
        Canvas { context, size in
            let step = size.width / CGFloat(lights.columns.count)
            let unit = size.height / 13
            let fade = min(36, size.width * 0.1)
            guard step > 0, unit > 0 else { return }
            for (index, column) in lights.columns.enumerated() where column.cap > 0 {
                let x = (CGFloat(index) + 0.5) * step
                let distance = foreground.reduce(fade) { current, rect in
                    min(current, max(rect.minX - x, x - rect.maxX))
                }
                let brightness = 0.14 + 0.76 * min(1, max(0, distance / fade))
                let count = Int((column.height * 10).rounded())
                func segment(_ row: Int) -> CGRect {
                    CGRect(x: x - step * 0.36, y: size.height - CGFloat(row + 2) * unit,
                           width: step * 0.72, height: unit * 0.65)
                }
                var stack = Path()
                for row in 0..<count { stack.addRect(segment(row)) }
                context.fill(stack, with: .color(tint.opacity(brightness)))
                let cap = Int((column.cap * 10).rounded())
                if cap > 0 {
                    let marker = segment(cap).offsetBy(dx: 0, dy: -unit * 0.32)
                    context.fill(Path(marker), with: .color(.primary.opacity(brightness * 0.78)))
                }
            }
        }
        .clipShape(Capsule())
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// All capsule effects share the same logarithmic bins. A peak component
/// preserves narrow notes when many bins are combined into a single region.
extension MixerAppearance.MeterStyle {
    var regionCount: Int {
        switch self {
        case .waveform: SpectrumLayout.bandCount
        case .gradient: 12
        case .outline: 6
        case .glow: 3
        }
    }

    /// Attack and release are seconds to cover 90% of a step at any frame rate.
    fileprivate var smoothing: (attack: TimeInterval, release: TimeInterval, peak: Float, neighbor: Float)? {
        switch self {
        case .gradient: (0.16, 0.50, 0.42, 0.14)
        case .outline: (0.19, 0.58, 0.39, 0.17)
        case .glow: (0.25, 0.75, 0.34, 0.18)
        case .waveform: nil
        }
    }

    func regions(_ bands: [Float]) -> [Float] {
        guard let smoothing, bands.count == SpectrumLayout.bandCount else { return bands }
        let width = bands.count / regionCount
        let levels: [Float] = stride(from: 0, to: bands.count, by: width).map { start in
            let slice = bands[start..<(start + width)]
            let mean = slice.reduce(0, +) / Float(width)
            let level = mean + smoothing.peak * ((slice.max() ?? 0) - mean)
            // Lift quieter bands without adding a glow at silence or clipping loud peaks.
            return level * (1.3 - 0.4 * level)
        }
        let shared = self == .glow ? levels.reduce(0, +) / Float(levels.count) : 0
        return levels.indices.map { i in
            let left = levels[max(0, i - 1)]
            let right = levels[min(levels.count - 1, i + 1)]
            let local = levels[i] + smoothing.neighbor * (left + right - 2 * levels[i])
            return self == .glow ? 0.78 * local + 0.22 * shared : local
        }
    }
}

struct CapsuleLevel: View {
    let style: MixerAppearance.MeterStyle
    let lights: MeterLights
    let foreground: [CGRect]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if style == .waveform {
            MeterWaveform(lights: lights, foreground: foreground)
        } else {
            let dark = scheme == .dark
            let tint = dark ? Color(red: 0.12, green: 0.88, blue: 0.79)
                            : Color(red: 0, green: 0.57, blue: 0.54)
            let blue = dark ? Color(red: 0.30, green: 0.71, blue: 1)
                            : Color(red: 0.12, green: 0.39, blue: 0.83)
            Canvas { context, size in
                let values = lights.columns.map(\.height)
                guard size.width > 0, size.height > 0, values.contains(where: { $0 > 0 }) else { return }
                let rect = CGRect(origin: .zero, size: size)
                let shell = Capsule().path(in: rect)
                context.clip(to: shell)
                let step = size.width / CGFloat(values.count)
                let floor = (values.max() ?? 0) * 0.24
                let colors = values.enumerated().map { i, value in
                    let color = style == .outline && (2...3).contains(i) ? blue : tint
                    return color.opacity(min(1, floor + value * 0.98))
                }
                let horizontal = GraphicsContext.Shading.linearGradient(Gradient(colors: colors),
                    startPoint: CGPoint(x: step / 2, y: 0), endPoint: CGPoint(x: size.width - step / 2, y: 0))
                switch style {
                case .gradient:
                    let bottom = size.height
                    var wave = Path()
                    wave.move(to: CGPoint(x: 0, y: bottom))
                    wave.addLine(to: CGPoint(x: 0, y: bottom * (1 - 0.76 * values[0])))
                    for i in values.indices {
                        let end = min(i + 1, values.count - 1)
                        let y = bottom * (1 - 0.76 * values[i])
                        let next = bottom * (1 - 0.76 * values[end])
                        wave.addQuadCurve(to: CGPoint(x: CGFloat(i + 1) * step, y: (y + next) / 2),
                                          control: CGPoint(x: (CGFloat(i) + 0.5) * step, y: y))
                    }
                    wave.addLine(to: CGPoint(x: size.width, y: bottom))
                    wave.closeSubpath()
                    context.drawLayer { layer in
                        layer.addFilter(.blur(radius: bottom * 0.075))
                        layer.fill(wave, with: .linearGradient(Gradient(colors: [tint.opacity(0.06), tint.opacity(0.64)]),
                            startPoint: CGPoint(x: 0, y: bottom * 0.24), endPoint: CGPoint(x: 0, y: bottom)))
                    }
                    context.clip(to: Path(CGRect(x: 0, y: bottom * 0.72, width: size.width, height: bottom * 0.28)))
                    context.stroke(shell, with: horizontal, lineWidth: 3)
                case .outline:
                    context.stroke(shell, with: horizontal, lineWidth: 4)
                    // The capsule clip keeps half of each stroke. Feather inward without a blur pass.
                    context.opacity = 0.19
                    context.stroke(shell, with: horizontal, lineWidth: 7)
                    context.opacity = 0.13
                    context.stroke(shell, with: horizontal, lineWidth: 10)
                    context.opacity = 0.065
                    context.stroke(shell, with: horizontal, lineWidth: 13)
                case .glow:
                    for (i, value) in values.enumerated() where value > 0 {
                        let color = i == 1 ? blue : tint
                        context.fill(shell, with: .radialGradient(Gradient(colors: [
                            color.opacity(value * (dark ? 0.55 : 0.42)), color.opacity(0)
                        ]), center: CGPoint(x: (CGFloat(i) + 0.5) * step, y: size.height * 0.7),
                            startRadius: 0, endRadius: step * 1.22))
                    }
                case .waveform: break
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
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
