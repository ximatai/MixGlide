import AppKit

enum MixGlideMark: String, CaseIterable, Sendable {
    case sliders, mixer, wave, speaker

    var title: String {
        switch self {
        case .sliders: L10n.text("Dual Sliders")
        case .mixer: L10n.text("Mixing Console")
        case .wave: L10n.text("Sound Wave")
        case .speaker: L10n.text("Classic Speaker")
        }
    }

    // Settings and the menu bar use the same monochrome artwork. Only the
    // live status item adds the dot indicating system audio use.
    func statusImage(inUse: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setFill()
            if inUse {
                NSBezierPath(ovalIn: NSRect(x: 0, y: self == .sliders ? 4 : 2, width: 3, height: 3)).fill()
            }
            switch self {
            case .sliders:
                // Cut out the thumbs so the background shows through in either appearance.
                for (x, y, knob) in [(4, 3, 14), (0, 10, 1)] {
                    let track = NSBezierPath(roundedRect: NSRect(x: x, y: y, width: 14, height: 5),
                                             xRadius: 2.5, yRadius: 2.5)
                    track.windingRule = .evenOdd
                    track.appendOval(in: NSRect(x: knob, y: y + 1, width: 3, height: 3))
                    track.fill()
                }
            case .mixer:
                for (x, y) in [(3.0, 11.5), (9.0, 6.5), (15.0, 10.0)] {
                    let top: CGFloat = x == 3 ? 7 : 2
                    NSBezierPath(roundedRect: NSRect(x: x - 0.8, y: top, width: 1.6, height: 16 - top),
                                 xRadius: 0.8, yRadius: 0.8).fill()
                    NSBezierPath(ovalIn: NSRect(x: x - 2.4, y: y - 2.4, width: 4.8, height: 4.8)).fill()
                }
            case .wave:
                for (index, height) in [4.0, 10, 15, 7, 11].enumerated() {
                    let bar = NSRect(x: 0.75 + CGFloat(index) * 3.6, y: 9 - height / 2, width: 2.1, height: height)
                    NSBezierPath(roundedRect: bar, xRadius: 1.05, yRadius: 1.05).fill()
                }
            case .speaker:
                guard let symbol = NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: nil) else {
                    return false
                }
                // Allow for the symbol's built-in side bearings.
                let height = 21 * symbol.size.height / symbol.size.width
                symbol.draw(in: NSRect(x: -1.5, y: 9 - height / 2, width: 21, height: height),
                            from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "MixGlide"
        return image
    }
}
