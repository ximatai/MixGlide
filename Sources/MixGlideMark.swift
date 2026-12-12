import AppKit

/// Two offset faders with opposite thumb positions. Negative space keeps the
/// thumbs legible when the menu bar tints the template black or white.
enum MixGlideMark {
    static func statusImage(inUse: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setFill()
            if inUse {
                NSBezierPath(ovalIn: NSRect(x: 0, y: 4, width: 3, height: 3)).fill()
            }
            for (x, y, knob) in [(4, 3, 14), (0, 10, 1)] {
                let track = NSBezierPath(roundedRect: NSRect(x: x, y: y, width: 14, height: 5),
                                         xRadius: 2.5, yRadius: 2.5)
                track.windingRule = .evenOdd
                track.appendOval(in: NSRect(x: knob, y: y + 1, width: 3, height: 3))
                track.fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "MixGlide"
        return image
    }
}
