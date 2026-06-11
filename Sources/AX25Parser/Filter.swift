import Foundation

/// FIR filter using a circular buffer.
public struct Filter {
    /// Apply FIR filter `f` to signal `x` (stored in a circular buffer at index `j`).
    /// - Parameters:
    ///   - x: circular buffer of samples (must be >= filter length)
    ///   - j: current write index into the buffer
    ///   - f: FIR filter coefficients
    /// - Returns: single filtered output sample
    public static func filter(x: [Float], j: Int, f: [Float]) -> Float {
        var c: Float = 0.0
        var idx = j
        for i in 0..<f.count {
            c += x[idx] * f[i]
            idx -= 1
            if idx == -1 { idx = x.count - 1 }
        }
        return c
    }

    /// Circular buffer correlation: sum of elements starting at j and going backwards.
    public static func sum(x: [Float], j: Int) -> Float {
        var c: Float = 0.0
        var idx = j
        for _ in 0..<x.count {
            c += x[idx]
            idx -= 1
            if idx == -1 { idx = x.count - 1 }
        }
        return c
    }

    /// Correlation of two circular buffers.
    public static func correlation(x: [Float], y: [Float], j: Int) -> Float {
        var c: Float = 0.0
        var idx = j
        for _ in 0..<x.count {
            c += x[idx] * y[idx]
            idx -= 1
            if idx == -1 { idx = x.count - 1 }
        }
        return c
    }
}
