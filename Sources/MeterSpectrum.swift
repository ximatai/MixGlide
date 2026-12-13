import Accelerate
import Foundation

/// Immutable copies leave the HAL owner before any analysis. No audio pointers
/// or sessions cross to the spectrum actor.
struct SpectrumWindow: Sendable {
    let rate: Double
    let left: [Float]
    let right: [Float]

    static func size(for rate: Double) -> Int {
        if rate > 104_000 { return 8192 }
        return rate > 52_000 ? 4096 : 2048
    }
}

/// A single serial worker reuses the FFT plans across applications.
actor SpectrumAnalyzer {
    private var plans: [Int: SpectrumPlan] = [:]

    func analyze(_ windows: [String: SpectrumWindow]) -> [String: [Float]] {
        var result: [String: [Float]] = [:]
        for (id, window) in windows {
            if Task.isCancelled { break }
            let size = SpectrumWindow.size(for: window.rate)
            if plans[size] == nil { plans[size] = SpectrumPlan(size: size) }
            result[id] = plans[size]?.levels(window)
        }
        return result
    }
}

final class SpectrumPlan {
    private let setup: FFTSetup
    private let logSize: vDSP_Length
    private let taper: [Float]
    private var real: [Float]
    private var imaginary: [Float]
    private var power: [Float]

    init?(size: Int) {
        guard size == 2048 || size == 4096 || size == 8192 else { return nil }
        logSize = vDSP_Length(size.trailingZeroBitCount)
        guard let fft = vDSP_create_fftsetup(logSize, FFTRadix(kFFTRadix2)) else { return nil }
        setup = fft
        taper = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized,
                            count: size, isHalfWindow: false)
        real = Array(repeating: 0, count: size)
        imaginary = real
        power = real
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    func levels(_ input: SpectrumWindow) -> [Float]? {
        let n = taper.count
        guard input.rate.isFinite, input.rate >= 8000, input.left.count == n, input.right.count == n else { return nil }
        // Pack L + iR into one complex FFT. Summing mirrored powers cancels
        // cross terms, including for out-of-phase stereo and one-sided input.
        vDSP.multiply(taper, input.left, result: &real)
        vDSP.multiply(taper, input.right, result: &imaginary)
        real.withUnsafeMutableBufferPointer { re in
            imaginary.withUnsafeMutableBufferPointer { im in
                var z = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                vDSP_fft_zip(setup, &z, 1, logSize, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&z, 1, &power, 1, vDSP_Length(n))
            }
        }
        let scale = 4 / Float(n * n) // Hann coherent gain, stereo mean square
        let hz = input.rate / Double(n)
        let low = max(SpectrumLayout.minimumHz, hz)
        let ratio = pow(min(SpectrumLayout.maximumHz, input.rate * 0.48) / low, 1 / Double(SpectrumLayout.bandCount))
        var edge = low / hz
        return (0..<SpectrumLayout.bandCount).map { _ in
            let next = edge * ratio
            // Narrow bass bands share the nearest bin. Wider bands select the
            // strongest bin so brief tones aren't diluted by neighboring silence.
            let first = max(1, Int(edge.rounded()))
            let end = min(n / 2, max(first + 1, Int(next.rounded())))
            edge = next
            var energy: Float = 0
            for k in first..<end { energy = max(energy, power[k] + power[n - k]) }
            guard energy.isFinite, energy > 0 else { return 0 }
            return min(1, max(0, 1 + log10f(energy * scale) / 7.2))
        }
    }
}
