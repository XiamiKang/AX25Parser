import Foundation

/// Interface for packet modulators that produce audio samples.
public protocol PacketModulator: SoundcardProducer {
    /// Prepare to transmit a packet.
    func prepareToTransmit(_ packet: Packet)

    /// Prepare to transmit a continuous flag sequence (e.g., for tuning).
    func prepareToTransmitFlags(seconds: Int)
}
