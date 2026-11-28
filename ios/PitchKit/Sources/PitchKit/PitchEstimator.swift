/// McLeod pitch method (MPM): the normalised square difference function, then the first of its
/// peaks that comes close to the highest one.
///
/// On its own it can pick an octave too high when the fundamental is weak (a small speaker). That
/// is why the result is only a hint: `NoteAnalyzer` checks it against harmonic templates.
enum PitchEstimator {
    struct Estimate: Sendable, Equatable {
        var hz: Float
        /// Height of the chosen peak, 0...1. Near 1 for a clean periodic sound.
        var clarity: Float
    }

    static func estimate(
        _ samples: ArraySlice<Float>, sampleRate: Float, minHz: Float, maxHz: Float,
        cutoff: Float = 0.9
    ) -> Estimate? {
        let x = Array(samples)
        let n = x.count
        let minLag = max(2, Int(sampleRate / maxHz))
        let maxLag = min(Int(sampleRate / minHz), n * 3 / 4)
        guard maxLag > minLag + 2, n > maxLag * 3 / 2 else { return nil }

        // m(tau) from prefix sums of squares; r(tau) by direct dot products.
        var prefix = [Double](repeating: 0, count: n + 1)
        for i in 0..<n { prefix[i + 1] = prefix[i] + Double(x[i]) * Double(x[i]) }
        guard prefix[n] > 1e-12 else { return nil }
        var nsdf = [Float](repeating: 0, count: maxLag + 2)
        x.withUnsafeBufferPointer { p in
            for tau in 1...(maxLag + 1) {
                let len = n - tau
                var r: Float = 0
                for j in 0..<len { r += p[j] * p[j + tau] }
                let m = prefix[len] + (prefix[n] - prefix[tau])
                nsdf[tau] = m > 1e-12 ? Float(2 * Double(r) / m) : 0
            }
        }

        // Skip the first positive lobe (lag 0), then take the highest point of each positive lobe.
        var tau = 1
        while tau <= maxLag, nsdf[tau] > 0 { tau += 1 }
        var peaks: [Int] = []
        while tau <= maxLag {
            while tau <= maxLag, nsdf[tau] <= 0 { tau += 1 }
            if tau > maxLag { break }
            var best = tau
            while tau <= maxLag, nsdf[tau] > 0 {
                if nsdf[tau] > nsdf[best] { best = tau }
                tau += 1
            }
            if best >= minLag, best < maxLag + 1 { peaks.append(best) }
        }
        guard let top = peaks.map({ nsdf[$0] }).max(), top > 0.3 else { return nil }
        guard let lag = peaks.first(where: { nsdf[$0] >= cutoff * top }) else { return nil }

        // Parabola through the peak and its neighbours.
        let a = nsdf[lag - 1], b = nsdf[lag], c = nsdf[lag + 1]
        let denom = a - 2 * b + c
        var shift: Float = 0
        var height = b
        if abs(denom) > 1e-9 {
            shift = 0.5 * (a - c) / denom
            shift = max(-1, min(1, shift))
            height = b - 0.25 * (a - c) * shift
        }
        let period = Float(lag) + shift
        guard period > 0 else { return nil }
        return Estimate(hz: sampleRate / period, clarity: min(1, max(0, height)))
    }
}
