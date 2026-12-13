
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
        print("PASS: live native slider, held position, release flush, return to origin and cancellation")
    }
}
