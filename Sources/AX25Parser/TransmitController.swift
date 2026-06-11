import Foundation

/// Receive-Transmit control for half-duplex operation (PTT).
public protocol TransmitController: AnyObject {
    /// Key the transmitter (PTT on).
    func startTransmitter()
    /// Unkey the transmitter (PTT off).
    func stopTransmitter()
    /// Close the PTT controller (release resources).
    func close()
}
