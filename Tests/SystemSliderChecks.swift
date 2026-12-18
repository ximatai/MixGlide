
// Compiled alongside SystemVolumeControl by the offline design review.
extension SystemOutputView {
    static func verifyVolumeDrag(in content: NSView) {
        let slider = SystemVolumeControl(frame: content.bounds)
        content.addSubview(slider)
        defer { slider.removeFromSuperview() }
        let token = SystemOutputToken(identity: UUID())
        var values: [Double] = []
        var finished: [UUID] = []
        var drag: UUID?
        slider.finishDrag = { id, target in
            precondition(target == token && id == drag)
            finished.append(id)
        }
        slider.update(volume: 0.4, token: token, cancellationRevision: .constant(0), enabled: true) { value, target, id in
            precondition(target == token && id != nil)
            drag = id
            values.append(value)
            return (true, value)
        }
        func move(_ value: Double) {
            slider.doubleValue = value
            slider.valueChanged(slider)
        }
        slider.trackVolume {
            move(0.5)
            precondition(values == [0.5])
            move(0.6)
            move(0.7)
            let deadline = Date(timeIntervalSinceNow: 1)
            while values.last != 0.7 && Date() < deadline {
                RunLoop.main.run(mode: .eventTracking, before: Date(timeIntervalSinceNow: 0.05))
            }
            precondition(values.last == 0.7 && finished.isEmpty)
            move(0.4)
        }
        precondition(values.last == 0.4 && finished.count == 1)
        slider.trackVolume {
            move(0.3)
            slider.cancelInput()
            move(0.8)
        }
        precondition(values.last == 0.3 && finished.count == 1)
        func scroll(_ lines: Int32, momentum: Bool = false, option: Bool = false) {
            let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                             wheel1: lines, wheel2: 0, wheel3: 0)!
            cg.flags = option ? .maskAlternate : []
            if momentum { cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 1) }
            slider.scrollWheel(with: NSEvent(cgEvent: cg)!)
        }
        values.removeAll()
        scroll(1)
        let wheelGesture = drag
        scroll(5)
        scroll(-1)
        precondition(drag == wheelGesture && values.count == 3)
        precondition(zip(values, [0.32, 0.34, 0.32]).allSatisfy { abs($0 - $1) < 0.0001 })
        scroll(1, momentum: true)
        scroll(-1, option: true)
        precondition(values.count == 3 && finished.count == 2)
        slider.update(volume: 0.99, token: token, cancellationRevision: .constant(0), enabled: true) { value, _, _ in
            values.append(value)
            return (true, value)
        }
        scroll(1)
        scroll(1)
        precondition(values.count == 4 && values.last == 1)
        slider.update(volume: 0.6, token: nil, cancellationRevision: .constant(1), enabled: false) { _, _, _ in
            fatalError("Disabled slider must ignore scrolling")
        }
        scroll(1)
        scroll(-1, momentum: true)
        precondition(finished.count == 2)
        print("PASS: native wheel step, grouping, momentum, modifiers, upper bound and device cancellation")
        print("PASS: live native slider, held position, release flush, return to origin and cancellation")
    }
}
