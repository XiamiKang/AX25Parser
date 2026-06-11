import Foundation

/// Interface for audio sample producers (modulators).
public protocol SoundcardProducer: AnyObject {
    /// Returns the transmit sample buffer to fill.
    func getTxSamplesBuffer() -> [Float]

    /// Fills the buffer with the next batch of samples.
    /// Returns the number of samples written, or 0 when idle/done.
    func getSamples() -> Int
}
