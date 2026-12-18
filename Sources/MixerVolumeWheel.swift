import AppKit
import SwiftUI

/// Percentage points shared by app rows, system output and microphone sliders.
struct VolumeWheelDelta {
    private var remainder: CGFloat = 0

    static func unmodified(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.option, .command, .control, .shift]).isEmpty
    }

    static func ended(_ event: NSEvent) -> Bool {
        !event.momentumPhase.isEmpty || !event.phase.intersection([.ended, .cancelled]).isEmpty
    }

    mutating func change(for event: NSEvent) -> CGFloat {
        let delta = event.scrollingDeltaY
        guard delta.isFinite, delta != 0, abs(delta) > abs(event.scrollingDeltaX) else { return 0 }
        let direction: CGFloat = event.isDirectionInvertedFromDevice ? -1 : 1
        let change: CGFloat
        if event.hasPreciseScrollingDeltas {
            remainder += direction * delta / 8
            change = min(4, max(-4, remainder.rounded(.towardZero)))
            remainder -= remainder.rounded(.towardZero)
        } else {
            // Ignore driver acceleration for a notched mouse wheel.
            change = direction * (delta > 0 ? 2 : -2)
        }
        return change
    }
}

/// One local monitor per visible mixer list. The view itself never intercepts clicks.
struct MixerVolumeWheel: NSViewRepresentable {
    let model: MixerModel
    let rows: [AudioApp]
    let layout: MixerAppearance.Layout
    let offset: CGFloat
    let blocked: Bool

    func makeNSView(context: Context) -> WheelView { WheelView() }

    func updateNSView(_ view: WheelView, context: Context) {
        if view.input?.layout != layout { view.finish() }
        view.input = self
    }

    static func dismantleNSView(_ view: WheelView, coordinator: ()) {
        view.detach()
    }

    final class WheelView: NSView {
        var input: MixerVolumeWheel?
        private var monitor: Any?
        private var target: AudioApp.ID?
        private var gesture: UUID?
        private var wheel = VolumeWheelDelta()
        private var timeout: Task<Void, Never>?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                guard event.type == .scrollWheel, window.isKeyWindow, window.isVisible,
                      window.attachedSheet == nil, NSEvent.pressedMouseButtons == 0 else {
                    self.finish()
                    return event
                }
                let point = self.convert(event.locationInWindow, from: nil)
                return self.consume(event, at: point) ? nil : event
            }
        }

        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            finish()
        }

        func finish() {
            timeout?.cancel()
            timeout = nil
            if let gesture { input?.model.endVolumeGesture(gesture) }
            gesture = nil
            wheel = VolumeWheelDelta()
            target = nil
        }

        func consume(_ event: NSEvent, at point: CGPoint) -> Bool {
            // Leave modified scrolling to the list when rows exceed the screen.
            guard let input, bounds.contains(point), visibleRect.contains(point),
                  VolumeWheelDelta.unmodified(event) else {
                finish()
                return false
            }
            let layout = input.layout
            let y = point.y + input.offset
            let index = Int(floor(y / layout.rowHeight))
            guard input.rows.indices.contains(index) else { finish(); return false }
            let row = CGRect(x: 5, y: CGFloat(index) * layout.rowHeight + (layout.rowHeight - layout.controlHeight) / 2,
                             width: bounds.width - 10, height: layout.controlHeight)
            let radius = layout == .capsule ? layout.controlHeight / 2 : 10
            guard NSBezierPath(roundedRect: row, xRadius: radius, yRadius: radius).contains(CGPoint(x: point.x, y: y)) else {
                finish()
                return false
            }
            let app = input.rows[index]
            let model = input.model
            guard !input.blocked, app.controllable, !model.needsConsent, !model.sceneChangePending,
                  model.apps.contains(where: { $0.id == app.id && $0.controllable }) else { finish(); return true }
            if VolumeWheelDelta.ended(event) {
                finish()
                return true
            }
            if event.phase.contains(.began) { finish() }
            // A trackpad swipe that began outside a row must not turn into a volume edit.
            if event.phase.contains(.changed), target != app.id { return true }
            if target != app.id { finish(); target = app.id }
            timeout?.cancel()
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                self?.finish()
            }
            let change = wheel.change(for: event)
            let current = model.preference(app).volume
            let next = min(100, max(0, current + Double(change)))
            guard next != current else { return true }
            if gesture == nil { gesture = model.beginVolumeGesture(for: app) }
            if let gesture { model.setVolume(for: app, to: next, gesture: gesture) }
            return true
        }
    }
}
