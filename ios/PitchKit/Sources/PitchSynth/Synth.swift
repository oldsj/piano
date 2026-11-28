#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A small deterministic random generator, so a synthetic test always hears the same noise.
public struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    public mutating func uniform() -> Float { Float(next() >> 11) / Float(1 << 53) }
    public mutating func gaussian() -> Float {
        let u1 = max(uniform(), 1e-9), u2 = uniform()
        return (-2 * log(u1)).squareRoot() * Float(cos(2 * Double.pi * Double(u2)))
    }
}

/// What a key sounds like through a keyboard's tiny speaker.
public struct Voice: Sendable {
    /// Amplitude of each harmonic (index 0 is the fundamental), before the speaker.
    public var harmonics: [Float]
    /// Corner of the speaker's high-pass, Hz. Below it the sound falls away steeply.
    public var speakerCornerHz: Float
    /// Time constant of the decay, seconds. A piano voice on a small keyboard: 0.1-0.4.
    public var decaySeconds: Float
    public var attackSeconds: Float
    /// Extra amplitude of a short noisy click at the start, relative to the tone.
    public var click: Float
    /// Detune in cents.
    public var detuneCents: Float

    public init(
        harmonics: [Float] = [1, 0.8, 0.6, 0.45, 0.35, 0.25, 0.2, 0.15, 0.1, 0.08],
        speakerCornerHz: Float = 200, decaySeconds: Float = 0.25, attackSeconds: Float = 0.004,
        click: Float = 0.15, detuneCents: Float = 0
    ) {
        self.harmonics = harmonics
        self.speakerCornerHz = speakerCornerHz
        self.decaySeconds = decaySeconds
        self.attackSeconds = attackSeconds
        self.click = click
        self.detuneCents = detuneCents
    }

    /// A small speaker: weak below 200 Hz.
    public static let smallSpeaker = Voice()
    /// The fundamental is gone altogether (a 2-inch speaker on a low key).
    public static var missingFundamental: Voice {
        var v = Voice()
        v.harmonics[0] = 0
        v.speakerCornerHz = 300
        return v
    }
    /// A piano voice that dies quickly.
    public static var fastDecay: Voice {
        var v = Voice()
        v.decaySeconds = 0.06
        return v
    }
    /// Energy mostly in the second harmonic, as on thin voices.
    public static var thin: Voice {
        Voice(harmonics: [0.3, 1, 0.5, 0.3, 0.15, 0.1, 0.05], speakerCornerHz: 250)
    }
}

public enum Synth {
    public static let sampleRate: Float = 48_000

    /// One key sounding for `seconds`, starting at the first sample.
    public static func tone(
        midi note: Int, voice: Voice = .smallSpeaker, seconds: Float = 0.6, amplitude: Float = 0.3,
        sampleRate: Float = Synth.sampleRate
    ) -> [Float] {
        let f0 = 440 * Float(pow(2.0, (Double(note - 69) + Double(voice.detuneCents) / 100) / 12))
        let count = Int(seconds * sampleRate)
        var out = [Float](repeating: 0, count: count)
        var peak: Float = 0
        for (index, level) in voice.harmonics.enumerated() {
            let h = Float(index + 1)
            let f = f0 * h
            guard level > 0, f < sampleRate / 2 - 500 else { continue }
            // Speaker response: a steep second-order-ish high-pass, and a soft top roll-off.
            let hp = 1 / (1 + pow(voice.speakerCornerHz / f, 4)).squareRoot()
            let lp = 1 / (1 + pow(f / 6_000, 2)).squareRoot()
            let a = level * hp * lp
            let w = 2 * Double.pi * Double(f) / Double(sampleRate)
            let phase = Double(h) * 0.7
            for i in 0..<count {
                out[i] += a * Float(sin(w * Double(i) + phase))
            }
        }
        for i in 0..<count {
            let t = Float(i) / sampleRate
            let attack = min(1, t / max(voice.attackSeconds, 1e-4))
            // A short fade at the very end, so the buffer does not stop with a click.
            let fade = min(1, (seconds - t) / 0.02)
            out[i] *= attack * fade * Float(exp(-Double(t / voice.decaySeconds)))
            peak = max(peak, abs(out[i]))
        }
        guard peak > 0 else { return out }
        let gain = amplitude / peak
        for i in 0..<count { out[i] *= gain }
        if voice.click > 0 {
            var rng = SplitMix64(seed: UInt64(note) &* 7919)
            let clickLength = Int(0.003 * sampleRate)
            for i in 0..<min(clickLength, count) {
                out[i] += voice.click * amplitude * rng.gaussian() * Float(1 - Double(i) / Double(clickLength))
            }
        }
        return out
    }

    /// Several tones placed on a timeline of `seconds`, each `(startSeconds, samples)`.
    public static func timeline(seconds: Float, events: [(start: Float, samples: [Float])]) -> [Float] {
        var out = [Float](repeating: 0, count: Int(seconds * sampleRate))
        for e in events {
            let s = Int(e.start * sampleRate)
            for (i, v) in e.samples.enumerated() where s + i < out.count { out[s + i] += v }
        }
        return out
    }

    public static func whiteNoise(count: Int, rms: Float, seed: UInt64) -> [Float] {
        var rng = SplitMix64(seed: seed)
        return (0..<count).map { _ in rng.gaussian() * rms }
    }

    /// Room-like noise: weighted towards low frequencies (a one-pole low-pass of white noise
    /// plus a little air).
    public static func roomNoise(count: Int, rms: Float, seed: UInt64) -> [Float] {
        var rng = SplitMix64(seed: seed)
        var lp: Float = 0
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let w = rng.gaussian()
            lp = 0.97 * lp + 0.03 * w
            out[i] = lp * 4 + 0.2 * w
        }
        return normalised(out, rms: rms)
    }

    /// Something like a person talking: a glottal pulse train gliding between 90 and 260 Hz,
    /// shaped by a few vowel resonances that change every syllable, with a syllable-rate
    /// amplitude envelope and gaps.
    public static func speechLike(count: Int, rms: Float, seed: UInt64) -> [Float] {
        var rng = SplitMix64(seed: seed)
        let sr = Double(sampleRate)
        var phase = 0.0
        var f0 = 90 + Double(rng.uniform()) * 120
        var target = f0
        var out = [Float](repeating: 0, count: count)
        // Three resonators (formants), re-aimed per syllable.
        var formants: [(f: Double, bw: Double)] = [(500, 80), (1500, 120), (2500, 160)]
        var z1 = [Double](repeating: 0, count: 3)
        var z2 = [Double](repeating: 0, count: 3)
        let syllable = Int(0.22 * sr)
        for i in 0..<count {
            if i % syllable == 0 {
                target = 90 + Double(rng.uniform()) * 170
                formants = [
                    (300 + Double(rng.uniform()) * 600, 80),
                    (900 + Double(rng.uniform()) * 1400, 120),
                    (2200 + Double(rng.uniform()) * 800, 160),
                ]
            }
            f0 += (target - f0) * 0.0004
            phase += f0 / sr
            var excitation = 0.0
            if phase >= 1 {
                phase -= 1
                excitation = 1
            }
            excitation += Double(rng.gaussian()) * 0.02
            var y = 0.0
            for k in 0..<3 {
                let r = exp(-Double.pi * formants[k].bw / sr)
                let c = 2 * r * cos(2 * Double.pi * formants[k].f / sr)
                let v = excitation + c * z1[k] - r * r * z2[k]
                z2[k] = z1[k]
                z1[k] = v
                y += v * (k == 0 ? 1 : 0.6)
            }
            let t = Double(i) / sr
            let envelope = max(0, sin(2 * Double.pi * 3.5 * t)) // pauses between syllables
            out[i] = Float(y * envelope)
        }
        return normalised(out, rms: rms)
    }

    public static func normalised(_ x: [Float], rms: Float) -> [Float] {
        var sum: Float = 0
        for s in x { sum += s * s }
        let current = (sum / Float(max(1, x.count))).squareRoot()
        guard current > 0 else { return x }
        return x.map { $0 * rms / current }
    }

    public static func mix(_ a: [Float], _ b: [Float]) -> [Float] {
        var out = a
        for i in 0..<min(a.count, b.count) { out[i] += b[i] }
        return out
    }

    public static func rms(_ x: [Float]) -> Float {
        var sum: Float = 0
        for s in x { sum += s * s }
        return (sum / Float(max(1, x.count))).squareRoot()
    }
}
