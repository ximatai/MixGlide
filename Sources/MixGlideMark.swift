import AppKit

struct SpeakerIndicator: Equatable {
    let percent: Int?
    let muted: Bool

    init(output: SystemOutputControlState, software: SoftwareOutputState?) {
        let active = software.flatMap { $0.uid == output.defaultUID && $0.phase == .active ? $0 : nil }
        muted = output.muted == true || active?.muted == true
        percent = (active?.volume ?? output.volume).flatMap {
            (0...1).contains($0) ? Int(($0 * 100).rounded()) : nil
        }
    }

    var symbol: String {
        if muted { return "speaker.slash.fill" }
        guard let percent else { return "speaker.wave.2.fill" }
        switch percent {
        case 0: return "speaker.fill"
        case 1...33: return "speaker.wave.1.fill"
        case 67...100: return "speaker.wave.3.fill"
        default: return "speaker.wave.2.fill"
        }
    }

    var description: String {
        if muted { return L10n.text("Muted") }
        guard let percent else { return L10n.text("System volume unavailable") }
        return L10n.text("Volume %@", L10n.percent(Double(percent)))
    }
}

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
    func statusImage(inUse: Bool, speakerSymbol: String = "speaker.wave.2.fill") -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setFill()
            if inUse {
                let dotY: CGFloat = switch self {
                case .sliders: 4
                case .speaker: 0
                default: 2
                }
                NSBezierPath(ovalIn: NSRect(x: 0, y: dotY, width: 3, height: 3)).fill()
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
                guard let symbol = NSImage(systemSymbolName: speakerSymbol, accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 12, weight: .medium)) else { return false }
                // Keep a common scale and a fixed menu-bar slot as waves appear.
                let size = symbol.size
                let rect = NSRect(x: 9 - size.width / 2, y: 9 - size.height / 2,
                                  width: size.width, height: size.height)
                symbol.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1,
                            respectFlipped: true, hints: nil)
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "MixGlide"
        return image
    }
}
