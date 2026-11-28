#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A radix-2 complex FFT with its tables built once. Plain Swift, so it behaves the same on an
/// iPad and a Mac.
struct FFT: Sendable {
    let size: Int
    private let cosTable: [Float]
    private let sinTable: [Float]
    private let reversed: [Int]

    init(size: Int) {
        precondition(size >= 2 && size & (size - 1) == 0, "FFT size must be a power of two")
        self.size = size
        var cosT = [Float](repeating: 0, count: size / 2)
        var sinT = [Float](repeating: 0, count: size / 2)
        for i in 0..<size / 2 {
            let angle = -2.0 * Double.pi * Double(i) / Double(size)
            cosT[i] = Float(cos(angle))
            sinT[i] = Float(sin(angle))
        }
        var rev = [Int](repeating: 0, count: size)
        var bits = 0
        while (1 << bits) < size { bits += 1 }
        for i in 0..<size {
            var r = 0
            var v = i
            for _ in 0..<bits {
                r = (r << 1) | (v & 1)
                v >>= 1
            }
            rev[i] = r
        }
        cosTable = cosT
        sinTable = sinT
        reversed = rev
    }

    /// In place. `real` and `imag` must both have `size` elements.
    func forward(real: inout [Float], imag: inout [Float]) {
        precondition(real.count == size && imag.count == size)
        for i in 0..<size {
            let j = reversed[i]
            if j > i {
                real.swapAt(i, j)
                imag.swapAt(i, j)
            }
        }
        real.withUnsafeMutableBufferPointer { re in
            imag.withUnsafeMutableBufferPointer { im in
                cosTable.withUnsafeBufferPointer { ct in
                    sinTable.withUnsafeBufferPointer { st in
                        var half = 1
                        while half < size {
                            let step = size / (half * 2)
                            var start = 0
                            while start < size {
                                for k in 0..<half {
                                    let wr = ct[k * step]
                                    let wi = st[k * step]
                                    let a = start + k
                                    let b = a + half
                                    let tr = wr * re[b] - wi * im[b]
                                    let ti = wr * im[b] + wi * re[b]
                                    re[b] = re[a] - tr
                                    im[b] = im[a] - ti
                                    re[a] += tr
                                    im[a] += ti
                                }
                                start += half * 2
                            }
                            half *= 2
                        }
                    }
                }
            }
        }
    }

    /// Hann-windowed magnitude spectrum of a real signal, zero padded (or cut) to `size`.
    /// Scaled so that a sine of amplitude A peaks at about A.
    func magnitudes(of samples: ArraySlice<Float>) -> [Float] {
        let n = min(samples.count, size)
        var re = [Float](repeating: 0, count: size)
        var im = [Float](repeating: 0, count: size)
        guard n > 1 else { return [Float](repeating: 0, count: size / 2 + 1) }
        var mean: Float = 0
        for s in samples.prefix(n) { mean += s }
        mean /= Float(n)
        var windowSum: Float = 0
        var i = 0
        for s in samples.prefix(n) {
            let w = 0.5 - 0.5 * Float(cos(2.0 * Double.pi * Double(i) / Double(n - 1)))
            re[i] = (s - mean) * w
            windowSum += w
            i += 1
        }
        forward(real: &re, imag: &im)
        let norm = 2 / max(windowSum, 1e-9)
        var out = [Float](repeating: 0, count: size / 2 + 1)
        for k in 0...(size / 2) {
            out[k] = (re[k] * re[k] + im[k] * im[k]).squareRoot() * norm
        }
        return out
    }
}
