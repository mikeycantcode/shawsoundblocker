import Accelerate
import Foundation

/// Accumulates realtime samples into an FFT window and reduces the magnitude
/// spectrum to a small number of log-spaced bands, in dB, normalised 0...1.
///
/// All state is touched only from the audio IO thread.
final class SpectrumAnalyzer {
    private let bandCount: Int
    private let log2n: vDSP_Length = 10
    private let fftSize = 1024

    private let fft: FFTSetup
    private var window: [Float]
    private var ring: [Float]
    private var ringFill = 0

    private var real: [Float]
    private var imaginary: [Float]
    private var magnitudes: [Float]

    /// Per-band peak hold so the chart falls smoothly instead of flickering.
    private var smoothed: [Float]
    private var edges: [Int] = []

    init(bandCount: Int) {
        self.bandCount = bandCount
        fft = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_DENORM))
        ring = [Float](repeating: 0, count: fftSize)
        real = [Float](repeating: 0, count: fftSize / 2)
        imaginary = [Float](repeating: 0, count: fftSize / 2)
        magnitudes = [Float](repeating: 0, count: fftSize / 2)
        smoothed = [Float](repeating: 0, count: bandCount)
    }

    deinit { vDSP_destroy_fftsetup(fft) }

    /// Computes log-spaced band edges spanning 40 Hz ... 16 kHz.
    func prepare(sampleRate: Double) {
        let binWidth = sampleRate / Double(fftSize)
        let low = 40.0, high = min(16_000.0, sampleRate / 2)
        edges = (0...bandCount).map { i in
            let frequency = low * pow(high / low, Double(i) / Double(bandCount))
            return max(1, min(fftSize / 2 - 1, Int(frequency / binWidth)))
        }
    }

    /// Returns bands once a full window has accumulated, otherwise nil.
    func process(_ samples: UnsafeBufferPointer<Float>) -> [Float]? {
        guard !edges.isEmpty else { return nil }

        var produced: [Float]?
        var index = 0
        while index < samples.count {
            let take = min(fftSize - ringFill, samples.count - index)
            for offset in 0..<take { ring[ringFill + offset] = samples[index + offset] }
            ringFill += take
            index += take
            if ringFill == fftSize {
                produced = transform()
                ringFill = 0
            }
        }
        return produced
    }

    private func transform() -> [Float] {
        var windowed = [Float](repeating: 0, count: fftSize)
        vDSP_vmul(ring, 1, window, 1, &windowed, 1, vDSP_Length(fftSize))

        var split = DSPSplitComplex(realp: &real, imagp: &imaginary)
        windowed.withUnsafeBufferPointer { pointer in
            pointer.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: fftSize / 2) {
                vDSP_ctoz($0, 2, &split, 1, vDSP_Length(fftSize / 2))
            }
        }
        vDSP_fft_zrip(fft, &split, 1, log2n, FFTDirection(FFT_FORWARD))
        vDSP_zvabs(&split, 1, &magnitudes, 1, vDSP_Length(fftSize / 2))

        let scale = 2.0 / Float(fftSize)
        for band in 0..<bandCount {
            let lower = edges[band], upper = max(edges[band + 1], edges[band] + 1)
            var sum: Float = 0
            for bin in lower..<upper { sum += magnitudes[bin] }
            let mean = sum / Float(upper - lower) * scale

            // -60 dBFS floor mapped onto 0...1.
            let db = 20 * log10(max(mean, 1e-7))
            let level = max(0, min(1, (db + 60) / 60))

            // Fast attack, slow release.
            smoothed[band] = level > smoothed[band]
                ? level
                : smoothed[band] * 0.82 + level * 0.18
        }
        return smoothed
    }
}
