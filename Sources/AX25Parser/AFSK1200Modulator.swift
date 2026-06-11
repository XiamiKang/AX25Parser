import Foundation

/// AFSK 1200 baud modulator (1200 Hz / 2200 Hz FSK).
///
/// Converts AX.25 packets into audio samples using Direct Digital Synthesis.
/// Handles NRZI encoding, bit stuffing, flag insertion, and preamble/trailer.
public class AFSK1200Modulator: PacketModulator {

    private let sampleRate: Int
    private let phaseIncF0: Float      // 1200 Hz
    private let phaseIncF1: Float      // 2200 Hz
    private let phaseIncSymbol: Float  // 1200 baud

    // MARK: - State

    private enum TxState {
        case idle, preamble, data, trailer
    }
    private var txState: TxState = .idle
    private var txBytes: [UInt8]?
    private var txIndex: Int = 0
    private var txDelay: Int = 20     // in 10ms units (default 500ms)
    private var txTail: Int = 0
    private var txSymbolPhase: Float = 0
    private var txDDSPhase: Float = 0
    private var txSamples: [Float]?
    private var txLastSymbol: Int = 0
    private var txStuffCount: Int = 0

    public init(sampleRate: Int) {
        self.sampleRate = sampleRate
        phaseIncF0 = Float(2.0 * .pi * 1200.0 / Double(sampleRate))
        phaseIncF1 = Float(2.0 * .pi * 2200.0 / Double(sampleRate))
        phaseIncSymbol = Float(2.0 * .pi * 1200.0 / Double(sampleRate))
    }

    public func setTxDelay(_ delay: Int) { txDelay = delay }
    public func setTxTail(_ tail: Int) { txTail = tail }

    // MARK: - Prepare

    public func prepareToTransmitFlags(seconds: Int) {
        guard txState == .idle else {
            logWarn("trying to transmit while modulator is busy, discarding")
            return
        }
        txBytes = nil
        txState = .preamble
        // number of flags needed for `seconds` duration
        txIndex = Int(ceil(Double(seconds) / (8.0 / 1200.0)))
        txSymbolPhase = 0
        txDDSPhase = 0
    }

    public func prepareToTransmit(_ packet: Packet) {
        guard txState == .idle else {
            logWarn("trying to transmit while modulator is busy, discarding")
            return
        }
        txBytes = packet.bytesWithCRC()
        txState = .preamble
        txIndex = Int(ceil(Double(txDelay) * 0.01 / (8.0 / 1200.0)))
        if txIndex < 1 { txIndex = 1 }
        txSymbolPhase = 0
        txDDSPhase = 0
    }

    // MARK: - Sample generation

    public func getTxSamplesBuffer() -> [Float] {
        if txSamples == nil {
            // Each byte generates up to 10 symbols, each symbol takes 1/1200s
            let count = Int(ceil((10.0 / 1200.0) * Double(sampleRate))) + 1
            txSamples = [Float](repeating: 0, count: count)
        }
        return txSamples!
    }

    /// Generate samples for one symbol period at frequency determined by `symbol` (0=1200Hz, 1=2200Hz).
    private func generateSymbolSamples(symbol: Int, into samples: inout [Float], at position: Int) -> Int {
        var count = 0
        var pos = position
        while txSymbolPhase < Float(2.0 * .pi) {
            samples[pos] = sin(txDDSPhase)
            txDDSPhase += (symbol == 0) ? phaseIncF0 : phaseIncF1
            txSymbolPhase += phaseIncSymbol
            if txDDSPhase > Float(2.0 * .pi) {
                txDDSPhase -= Float(2.0 * .pi)
            }
            pos += 1
            count += 1
        }
        txSymbolPhase -= Float(2.0 * .pi)
        return count
    }

    /// Encode one byte into symbols using NRZI with optional bit stuffing.
    private func byteToSymbols(_ bits: UInt8, stuff: Bool) -> Int {
        var position = 0
        var b = bits
        guard var samples = txSamples else { return 0 }

        for _ in 0..<8 {
            let bit = Int(b) & 1
            b >>= 1

            if bit == 0 {
                // NRZI: 0 = toggle frequency
                let symbol = (txLastSymbol == 0) ? 1 : 0
                let n = generateSymbolSamples(symbol: symbol, into: &samples, at: position)
                position += n
                if stuff { txStuffCount = 0 }
                txLastSymbol = symbol
            } else {
                // NRZI: 1 = keep frequency
                let symbol = (txLastSymbol == 0) ? 0 : 1
                let n = generateSymbolSamples(symbol: symbol, into: &samples, at: position)
                position += n
                if stuff { txStuffCount += 1 }
                txLastSymbol = symbol

                // Bit stuffing: after 5 consecutive 1s, stuff a 0
                if stuff && txStuffCount == 5 {
                    let stuffedSymbol = (txLastSymbol == 0) ? 1 : 0
                    let n2 = generateSymbolSamples(symbol: stuffedSymbol, into: &samples, at: position)
                    position += n2
                    txStuffCount = 0
                    txLastSymbol = stuffedSymbol
                }
            }
        }
        txSamples = samples
        return position
    }

    public func getSamples() -> Int {
        guard txSamples != nil else { return 0 }

        var count: Int

        switch txState {
        case .idle:
            return 0

        case .preamble:
            count = byteToSymbols(0x7E, stuff: false)
            txIndex -= 1
            if txIndex == 0 {
                txState = .data
                txIndex = 0
                txStuffCount = 0
            }

        case .data:
            if txBytes == nil {
                // just flags / tuning
                txState = .idle
                return 0
            }
            count = byteToSymbols(txBytes![txIndex], stuff: true)
            txIndex += 1
            if txIndex == txBytes!.count {
                txState = .trailer
                txIndex = (txTail <= 0) ? 2 : Int(ceil(Double(txTail) * 0.01 / (8.0 / 1200.0)))
                if txTail < 2 { txTail = 2 }
            }

        case .trailer:
            count = byteToSymbols(0x7E, stuff: false)
            txIndex -= 1
            if txIndex == 0 {
                txState = .idle
            }
        }

        return count
    }
}

private func logWarn(_ msg: String) {
    FileHandle.standardError.write(Data("Warning: \(msg)\n".utf8))
}
