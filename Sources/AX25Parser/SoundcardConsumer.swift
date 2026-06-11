import Foundation

/// Base class for audio consumers.
/// Provides peak-level tracking and forwards samples to the DSP chain.
open class SoundcardConsumer {
    public let sampleRate: Int
    public private(set) var peak: Float = 0.0
    private var decay: Float

    public init(sampleRate: Int) {
        self.sampleRate = sampleRate
        self.decay = Float(1.0 - exp(log(0.5) / Double(sampleRate)))
    }

    /// Called by the audio capture layer with PCM samples.
    /// Tracks peak level, then forwards to the subclass DSP.
    public func addSamples(_ samples: [Float], count n: Int) {
        for i in 0..<n {
            let abs = samples[i] >= 0 ? samples[i] : -samples[i]
            if abs > peak {
                peak = abs
            } else {
                peak = peak - (peak * decay)
            }
        }
        addSamplesPrivate(samples, count: n)
    }

    /// Subclass override: process `n` samples from the buffer.
    open func addSamplesPrivate(_ samples: [Float], count n: Int) {
        // subclass implements
    }
}
