import Foundation

/// Base class for packet demodulators.
open class PacketDemodulator: SoundcardConsumer {
    /// Data carrier detect — indicates a valid signal is being received.
    open func dcd() -> Bool { return false }
}
