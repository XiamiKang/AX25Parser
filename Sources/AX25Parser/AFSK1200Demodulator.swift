import Foundation

/// AFSK 1200 baud demodulator (1200 Hz / 2200 Hz FSK).
///
/// Implements the full DSP receive chain:
///  1. FIR band-pass filtering
///  2. Complex correlation at 1200/2200 Hz
///  3. Difference detection
///  4. Zero-crossing bit timing recovery
///  5. NRZI decoding with bit unstuffing
///  6. Flag (0x7E) synchronization
///  7. Packet assembly and CRC validation
public class AFSK1200Demodulator: PacketDemodulator {

    private let emphasis: Int
    private let tdFilter: [Float]
    private let cdFilter: [Float]

    private let samplesPerBit: Float
    private let phaseIncF0: Float
    private let phaseIncF1: Float
    private let phaseIncSymbol: Float

    // MARK: - Circular buffers

    private var u1: [Float]          // input buffer
    private var x: [Float]           // filtered buffer
    private var c0Real: [Float]      // 1200Hz correlation real
    private var c0Imag: [Float]      // 1200Hz correlation imag
    private var c1Real: [Float]      // 2200Hz correlation real
    private var c1Imag: [Float]      // 2200Hz correlation imag
    private var diff: [Float]        // difference (c0 - c1)

    // MARK: - Circular buffer indices

    private var jTD: Int = 0
    private var jCD: Int = 0
    private var jCorr: Int = 0

    // MARK: - Phase accumulators

    private var phaseF0: Float = 0
    private var phaseF1: Float = 0

    // MARK: - Bit recovery state

    private var t: Int = 0                    // running sample counter
    private var lastTransition: Int = 0
    private var previousFDiff: Float = 0
    private var data: UInt8 = 0
    private var bitCount: Int = 0

    // MARK: - Flag detection

    private var flagCount: Int = 0
    private var flagSeparatorSeen: Bool = false

    // MARK: - Packet under construction

    private var packet: Packet?
    private weak var handler: PacketHandler?

    // MARK: - Statistics

    private var f0PeriodCount: Int = 0
    private var f1PeriodCount: Int = 0
    private var f0Max: Float = 0
    private var f1Min: Float = 0
    private var f0CurrentMax: Float = 0
    private var f1CurrentMin: Float = 0
    private var maxPeriodError: Float = 0

    // MARK: - State machine

    private enum State {
        case waiting, justSeenFlag, decoding
    }
    private var state: State = .waiting

    // MARK: - Carrier detect

    private var dataCarrier: Bool = false
    public override func dcd() -> Bool { return dataCarrier }

    // MARK: - Interpolation (8000Hz -> 16000Hz)

    private var interpolate: Bool = false
    private var interpolateLast: Float = 0
    private var interpolateOriginal: Bool = true

    // MARK: - Init

    /// Create an AFSK1200 demodulator.
    /// - Parameters:
    ///   - sampleRate: Must be in AFSK1200Filters.sampleRates, or 8000 (auto-upsampled)
    ///   - filterLength: Requested FIR filter length (actual length selected from pre-computed tables)
    ///   - emphasis: 0 = flat (discriminator), 6 = 6dB de-emphasis
    ///   - handler: Callback for decoded packets
    public init(sampleRate: Int, filterLength: Int = 1, emphasis: Int = 6, handler: PacketHandler? = nil) throws {
        var actualRate = sampleRate
        var interp = false

        if sampleRate == 8000 {
            interp = true
            actualRate = 16000
        }

        self.emphasis = emphasis
        self.handler = handler

        // Find sample rate index
        let rates = AFSK1200Filters.sampleRates
        guard let rateIndex = rates.firstIndex(of: actualRate) else {
            throw NSError(domain: "AFSK1200", code: 1,
                         userInfo: [NSLocalizedDescriptionKey: "Sample rate \(actualRate) not supported"])
        }

        let tdf: [[[Float]]]
        switch emphasis {
        case 0:
            tdf = AFSK1200Filters.timeDomainFilterNone
        case 6:
            tdf = AFSK1200Filters.timeDomainFilterFull
        default:
            logWarn("Filter for de-emphasis of \(emphasis)dB is not available, using 6dB")
            tdf = AFSK1200Filters.timeDomainFilterFull
        }

        // Select filter group matching requested length
        var filterIndex = 0
        for i in 0..<tdf.count {
            if tdf[i][rateIndex].count == filterLength {
                filterIndex = i
                break
            }
        }
        // If no match, use the longest filter
        if filterIndex == 0 && tdf[0][rateIndex].count != filterLength {
            filterIndex = tdf.count - 1
            if filterLength != tdf[filterIndex][rateIndex].count {
                logWarn("Filter length \(filterLength) not supported, using length \(tdf[filterIndex][rateIndex].count)")
            }
        }

        self.tdFilter = tdf[filterIndex][rateIndex]
        self.cdFilter = AFSK1200Filters.correlationDiffFilter[filterIndex][rateIndex]

        self.samplesPerBit = Float(actualRate) / 1200.0
        self.phaseIncF0 = Float(2.0 * .pi * 1200.0 / Double(actualRate))
        self.phaseIncF1 = Float(2.0 * .pi * 2200.0 / Double(actualRate))
        self.phaseIncSymbol = Float(2.0 * .pi * 1200.0 / Double(actualRate))

        // Allocate circular buffers
        u1 = [Float](repeating: 0, count: tdFilter.count)
        x  = [Float](repeating: 0, count: tdFilter.count)

        let corrLen = Int(floor(samplesPerBit))
        c0Real = [Float](repeating: 0, count: corrLen)
        c0Imag = [Float](repeating: 0, count: corrLen)
        c1Real = [Float](repeating: 0, count: corrLen)
        c1Imag = [Float](repeating: 0, count: corrLen)

        diff = [Float](repeating: 0, count: cdFilter.count)

        interpolate = interp
        interpolateOriginal = true

        super.init(sampleRate: actualRate)
    }

    // MARK: - Statistics

    private func statsInit() {
        f0PeriodCount = 0
        f1PeriodCount = 0
        f0Max = 0
        f1Min = 0
        maxPeriodError = 0
    }

    private func statsFinalize() {
        if f0PeriodCount > 0 { f0Max /= Float(f0PeriodCount) }
        if f1PeriodCount > 0 { f1Min /= Float(f1PeriodCount) }
    }

    // MARK: - DSP Processing

    public override func addSamplesPrivate(_ samples: [Float], count n: Int) {
        var i = 0
        while i < n {
            let sample: Float
            if interpolate {
                if interpolateOriginal {
                    sample = samples[i]
                    interpolateLast = sample
                    interpolateOriginal = false
                    i += 1
                } else {
                    sample = 0.5 * (samples[i] + interpolateLast)
                    interpolateOriginal = true
                }
            } else {
                sample = samples[i]
                i += 1
            }

            // Feed into time-domain filter
            u1[jTD] = sample
            x[jTD] = Filter.filter(x: u1, j: jTD, f: tdFilter)

            // Compute correlation with 1200Hz and 2200Hz carriers
            c0Real[jCorr] = x[jTD] * cos(phaseF0)
            c0Imag[jCorr] = x[jTD] * sin(phaseF0)
            c1Real[jCorr] = x[jTD] * cos(phaseF1)
            c1Imag[jCorr] = x[jTD] * sin(phaseF1)

            phaseF0 += phaseIncF0
            if phaseF0 > Float(2.0 * .pi) { phaseF0 -= Float(2.0 * .pi) }
            phaseF1 += phaseIncF1
            if phaseF1 > Float(2.0 * .pi) { phaseF1 -= Float(2.0 * .pi) }

            // Sum correlations over one bit period (circular)
            let cr0 = Filter.sum(x: c0Real, j: jCorr)
            let ci0 = Filter.sum(x: c0Imag, j: jCorr)
            let c0 = sqrt(cr0 * cr0 + ci0 * ci0)

            let cr1 = Filter.sum(x: c1Real, j: jCorr)
            let ci1 = Filter.sum(x: c1Imag, j: jCorr)
            let c1 = sqrt(cr1 * cr1 + ci1 * ci1)

            // Difference signal (positive = 1200Hz detected, negative = 2200Hz detected)
            diff[jCD] = c0 - c1

            // Smooth the difference signal
            let fdiff = Filter.filter(x: diff, j: jCD, f: cdFilter)

            // Zero-crossing detection for bit timing
            if (previousFDiff * fdiff < 0) || previousFDiff == 0 {
                // Transition detected (zero crossing)
                let p = t - lastTransition
                lastTransition = t
                let bits = Int(round(Float(p) / samplesPerBit))

                // Collect statistics
                if fdiff < 0 {
                    // Last period was 1200Hz (f0)
                    f0PeriodCount += 1
                    f0Max += f0CurrentMax
                    let err = abs(Float(bits) - (Float(p) / samplesPerBit))
                    if err > maxPeriodError { maxPeriodError = err }
                    f1CurrentMin = fdiff
                } else {
                    // Last period was 2200Hz (f1)
                    f1PeriodCount += 1
                    f1Min += f1CurrentMin
                    let err = abs(Float(bits) - (Float(p) / samplesPerBit))
                    if err > maxPeriodError { maxPeriodError = err }
                    f0CurrentMax = fdiff
                }

                if bits == 0 || bits > 7 {
                    // Invalid — reset
                    state = .waiting
                    dataCarrier = false
                    flagCount = 0
                } else {
                    if bits == 7 {
                        // Flag byte (0x7E pattern in NRZI)
                        flagCount += 1
                        flagSeparatorSeen = false
                        data = 0
                        bitCount = 0

                        switch state {
                        case .waiting:
                            state = .justSeenFlag
                            dataCarrier = true
                            statsInit()
                        case .justSeenFlag:
                            break
                        case .decoding:
                            // Flag terminates current packet
                            if let pkt = packet, pkt.terminate() {
                                statsFinalize()
                                let stats: [Float] = [Float(emphasis),
                                                      (f1Min != 0) ? f0Max / -f1Min : 0,
                                                      maxPeriodError]
                                pkt.statistics = stats
                                if let h = handler {
                                    h.handlePacket(pkt.bytesWithoutCRC())
                                } else {
                                    logWarn("\(pkt)")
                                }
                            }
                            packet = nil
                            state = .justSeenFlag
                        }
                    } else {
                        // Data bits
                        switch state {
                        case .waiting:
                            break
                        case .justSeenFlag:
                            state = .decoding
                            // fall through to decode
                        case .decoding:
                            break
                        }

                        if state == .decoding {
                            if bits != 1 {
                                flagCount = 0
                            } else {
                                if flagCount > 0 && !flagSeparatorSeen {
                                    flagSeparatorSeen = true
                                } else {
                                    flagCount = 0
                                }
                            }

                            // Recover bits: `bits` bit periods between transitions
                            // = (bits-1) ones followed by 1 zero (the transition)
                            for _ in 0..<(bits - 1) {
                                bitCount += 1
                                data >>= 1
                                data |= 0x80  // shift in a 1
                                if bitCount == 8 {
                                    if packet == nil { packet = Packet() }
                                    if !packet!.addByte(data) {
                                        state = .waiting
                                        dataCarrier = false
                                    }
                                    data = 0
                                    bitCount = 0
                                }
                            }

                            // The zero bit (unless it was a stuffed zero after 5 ones)
                            if bits - 1 != 5 {
                                bitCount += 1
                                data >>= 1
                                // 0 bit — no need to set MSB
                                if bitCount == 8 {
                                    if packet == nil { packet = Packet() }
                                    if !packet!.addByte(data) {
                                        state = .waiting
                                        dataCarrier = false
                                    }
                                    data = 0
                                    bitCount = 0
                                }
                            }
                        }
                    }
                }
            }

            previousFDiff = fdiff

            // Advance all circular buffer indices
            t += 1
            jTD += 1
            if jTD == tdFilter.count { jTD = 0 }
            jCD += 1
            if jCD == cdFilter.count { jCD = 0 }
            jCorr += 1
            if jCorr == c0Real.count { jCorr = 0 }
        }
    }
}

private func logWarn(_ msg: String) {
    FileHandle.standardError.write(Data("Warning: \(msg)\n".utf8))
}
