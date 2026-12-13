import SwiftUI

enum ThemeColor: String, CaseIterable {
    case system, glacier, lavender, blueViolet, silver, amber, ocean

    var title: String {
        switch self {
        case .system: L10n.text("Follow System")
        case .glacier: L10n.text("Glacier Blue")
        case .lavender: L10n.text("Misty Violet")
        case .blueViolet: L10n.text("Blue to Violet")
        case .silver: L10n.text("Moonlight Silver")
        case .amber: L10n.text("Amber Gold")
        case .ocean: L10n.text("Blue to Cyan")
        }
    }

    /// The same left-to-right colors drive the swatch, symbols and live rendering.
    func ramp(in scheme: ColorScheme) -> Ramp {
        let light = scheme == .light
        switch self {
        case .system: return Ramp(system: Color(nsColor: .controlAccentColor), light: light)
        case .glacier: return Ramp(light ? 0x287CB3 : 0x79BCE8)
        case .lavender: return Ramp(light ? 0x7856BE : 0xAB9BE8)
        case .blueViolet: return light ? Ramp(0x227CD0, 0x7854CB) : Ramp(0x72B6F2, 0xA397EE)
        case .silver: return Ramp(light ? 0x657589 : 0xC4D0DF)
        case .amber: return Ramp(light ? 0xAE6516 : 0xE9B978)
        case .ocean: return light ? Ramp(0x326EC6, 0x00888D) : Ramp(0x649FE8, 0x70C9D1)
        }
    }

    // Filled controls need contrast against their white labels in either appearance.
    var controlTint: Color? { self == .system ? nil : ramp(in: .light).accent }

    struct Ramp: Equatable {
        let start: Color
        let end: Color

        // Let native controls draw their own accent when following macOS.
        let overrideColor: Color?
        var accent: Color { overrideColor ?? start }

        fileprivate init(system: Color, light: Bool) {
            start = system
            end = system.mix(with: light ? .black : .white, by: 0.16)
            overrideColor = nil
        }

        fileprivate init(_ first: Int, _ last: Int? = nil) {
            func rgb(_ value: Int) -> Color {
                Color(red: Double(value >> 16) / 255, green: Double((value >> 8) & 255) / 255,
                      blue: Double(value & 255) / 255)
            }
            start = rgb(first)
            end = last.map(rgb) ?? start
            overrideColor = last == nil ? start : start.mix(with: end, by: 0.5)
        }

        func at(_ index: Int, count: Int) -> Color {
            guard start != end, count > 1 else { return start }
            return start.mix(with: end, by: Double(index) / Double(count - 1))
        }

        var gradient: Gradient { Gradient(colors: [start, end]) }
    }
}

extension EnvironmentValues {
    @Entry var mixerRamp = ThemeColor.system.ramp(in: .light)
}
