import Foundation

/// Combines two AFSK1200 demodulators (flat and 6dB de-emphasis) for robust decoding.
///
/// This handles both discriminator (flat) audio and de-emphasized audio simultaneously.
/// Duplicate packet detection is built in — if both demodulators decode the same packet,
/// only one copy is forwarded to the handler.
public class AFSK1200MultiDemodulator: PacketDemodulator {

    private class InnerHandler: PacketHandler {
        weak var owner: AFSK1200MultiDemodulator?
        let demodID: Int
        init(id: Int) {
            self.demodID = id
        }
        func handlePacket(_ bytes: [UInt8]) {
            owner?.handlePacket(bytes, from: demodID)
        }
    }

    private let d0: AFSK1200Demodulator  // flat (no de-emphasis)
    private let d6: AFSK1200Demodulator  // 6dB de-emphasis

    private weak var handler: PacketHandler?

    // Duplicate detection
    private var lastPacket: [UInt8]?
    private var lastDemod: Int = -1
    private var packetCount: Int = 0
    private var d0Count: Int = 0
    private var d6Count: Int = 0
    private var bothCount: Int = 0

    public init(sampleRate: Int, handler: PacketHandler?) throws {
        self.handler = handler

        let h0 = InnerHandler(id: 0)
        let h6 = InnerHandler(id: 6)

        d0 = try AFSK1200Demodulator(sampleRate: sampleRate, filterLength: 1,
                                      emphasis: 0, handler: h0)
        d6 = try AFSK1200Demodulator(sampleRate: sampleRate, filterLength: 1,
                                      emphasis: 6, handler: h6)

        super.init(sampleRate: sampleRate)

        h0.owner = self
        h6.owner = self
    }

    private func handlePacket(_ bytes: [UInt8], from demodID: Int) {
        if let last = lastPacket, lastDemod != demodID, last == bytes {
            // Duplicate — same packet from the other demodulator
            if lastDemod == 0 { d0Count -= 1 }
            else { d6Count -= 1 }
            bothCount += 1
        } else {
            packetCount += 1
            if demodID == 0 { d0Count += 1 }
            else { d6Count += 1 }
            lastDemod = demodID
            lastPacket = bytes
            handler?.handlePacket(bytes)
        }
    }

    public override func addSamplesPrivate(_ samples: [Float], count n: Int) {
        d0.addSamples(samples, count: n)
        d6.addSamples(samples, count: n)
    }

    public override func dcd() -> Bool {
        return d0.dcd() || d6.dcd()
    }
}
