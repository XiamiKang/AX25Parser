import Foundation

/// Callback interface for receiving decoded AX.25 packets from a demodulator.
public protocol PacketHandler: AnyObject {
    func handlePacket(_ bytes: [UInt8])
}
