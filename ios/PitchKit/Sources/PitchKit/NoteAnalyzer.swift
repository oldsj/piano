#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Every number that shapes the detector, in one place so the spike can tune it from data.
public struct AnalysisConfig: Sendable, Equatable {
    public var sampleRate: Float = 48_000
    /// Samples after the attack that are skipped (the key click and the speaker's start-up).
    public var skipSeconds: Float = 0.010
    /// Window after the skip for the quick first answer (60 ms after the key press in all).
    public var provisionalWindowSeconds: Float = 0.050
    /// Window after the skip for the settled answer (150 ms after the key press in all).
    public var finalWindowSeconds: Float = 0.140
    /// A window quieter than this (RMS, dBFS) is silence.
    public var minLevelDBFS: Float = -62
    public var fftSize = 16_384
    public var bandMinHz: Float = 60
    public var bandMaxHz: Float = 4_500
    public var maxHarmonics = 8
    /// How far a harmonic may sit from its ideal place, in semitones.
    public var harmonicToleranceSemitones: Float = 0.35
    /// Wait mode accepts the expected note when its score is at least this share of the best.
    public var acceptRatio: Float = 0.7
    /// A note scoring less than this was not heard.
    public var minScore: Float = 0.15
    /// How much the time-domain pitch estimate narrows the candidates (0 = not at all).
    public var pitchPriorStrength: Float = 0.5

    public init() {}

    func windowSamples(for stage: AnalysisStage) -> Int {
        Int((stage == .final ? finalWindowSeconds : provisionalWindowSeconds) * sampleRate)
    }
    var skipSamples: Int { Int(skipSeconds * sampleRate) }
}

public enum AnalysisStage: Sendable, Equatable {
    /// Quick: about 60 ms after the key press. For the first reaction on screen.
    case provisional
    /// Settled: about 150 ms after the key press. For scoring.
    case final
}

/// Open-set answer: which key was it?
public struct Detection: Sendable, Equatable {
    public let note: Int
    /// 0...1: how much to believe it.
    public let confidence: Float
    /// A second key that sounds nearly as strong (a two-key accident), not an octave of `note`.
    public let alsoHeard: Int?
    /// Pitch from the waveform, folded to the octave of `note`.
    public let estimatedHz: Float?
}

public enum Verdict: Sendable, Equatable {
    case accepted
    case wrongNote(heard: Int)
    case nothingHeard
}

/// Closed-set answer to "was the expected note just played?"
public struct ExpectedResult: Sendable, Equatable {
    public let verdict: Verdict
    /// 0...1: how much to believe the verdict.
    public let confidence: Float
}

/// Everything learned from one key press, kept so that both answers come from the same numbers.
public struct Analysis: Sendable {
    public let profile: KeyboardProfile
    public let config: AnalysisConfig
    public let levelDBFS: Float
    /// Score per key, 0...1, in profile order (lowest key first). All zero for silence.
    public let scores: [Float]
    public let pitchHz: Float?
    public let clarity: Float
    /// 1 when the pitch is steady through the window, down to 0.5 when it moves (speech).
    public let stability: Float
    /// How sharply the sound rose at the attack: the level 0-20 ms after it against 10-40 ms
    /// before it, in dB. A key struck in a quiet room is 20 dB or more; speech and a sustained
    /// sound rise slowly. Reported, not used to decide, until recordings show where the line is.
    public let attackRiseDB: Float?

    public func score(of note: Int) -> Float {
        guard profile.contains(note) else { return 0 }
        return scores[note - profile.lowestNote]
    }

    private var ranked: [(note: Int, score: Float)] {
        scores.enumerated().map { (profile.lowestNote + $0.offset, $0.element) }
            .sorted { $0.score > $1.score }
    }

    /// Open-set: the most likely key, or nil when nothing was heard.
    public var detection: Detection? {
        let r = ranked
        guard let best = r.first, best.score >= config.minScore else { return nil }
        let second = r.dropFirst().first(where: { abs($0.note - best.note) % 12 != 0 })?.score ?? 0
        let margin = 1 - min(1, second / best.score)
        let strength = min(1, best.score / 0.5)
        let confidence = strength * (0.4 + 0.6 * margin) * stability
        let alsoHeard = r.dropFirst().first(where: {
            abs($0.note - best.note) % 12 != 0 && $0.score >= config.acceptRatio * best.score
                && $0.score >= config.minScore
        })?.note
        var folded: Float?
        if let hz = pitchHz {
            let f = Note.frequency(best.note)
            folded = hz * Float(pow(2.0, Double(Int(log2(Double(f / hz)).rounded()))))
        }
        return Detection(
            note: best.note, confidence: min(1, max(0, confidence)), alsoHeard: alsoHeard,
            estimatedHz: folded)
    }

    /// Closed set (wait mode): was `note` played, was a different key played, or nothing?
    public func expected(_ note: Int) -> ExpectedResult {
        let r = ranked
        guard let best = r.first, best.score >= config.minScore else {
            return ExpectedResult(verdict: .nothingHeard, confidence: 0)
        }
        let mine = score(of: note)
        if mine >= config.minScore, mine >= config.acceptRatio * best.score {
            return ExpectedResult(
                verdict: .accepted, confidence: min(1, mine / 0.5) * stability)
        }
        // Not heard at all, or a different key is clearly louder in the template.
        let strength = min(1, best.score / 0.5) * stability
        return ExpectedResult(
            verdict: .wrongNote(heard: best.note),
            confidence: strength * (1 - min(1, mine / best.score)))
    }
}

/// The detector: a recorded key press (a buffer and where its attack is) in, an `Analysis` out.
///
/// Pure: the same samples always give the same answer, on an iPad or a Mac.
public struct NoteAnalyzer: Sendable {
    public let profile: KeyboardProfile
    public let config: AnalysisConfig
    private let fft: FFT

    public init(profile: KeyboardProfile, config: AnalysisConfig = AnalysisConfig()) {
        self.profile = profile
        self.config = config
        fft = FFT(size: config.fftSize)
    }

    // MARK: The two APIs

    /// Wait mode: is this the key we are waiting for?
    public func expected(
        note: Int, samples: [Float], onset: Int, stage: AnalysisStage = .final
    ) -> ExpectedResult {
        analyze(samples: samples, onset: onset, stage: stage).expected(note)
    }

    /// Free play: which key was it? Nil when nothing was heard.
    public func detect(
        samples: [Float], onset: Int, stage: AnalysisStage = .final
    ) -> Detection? {
        analyze(samples: samples, onset: onset, stage: stage).detection
    }

    // MARK: Analysis

    /// How many samples after `onset` an analysis for this stage needs.
    public func samplesNeeded(stage: AnalysisStage) -> Int {
        config.skipSamples + config.windowSamples(for: stage)
    }

    public func analyze(
        samples: [Float], onset: Int, stage: AnalysisStage = .final
    ) -> Analysis {
        let start = max(0, onset + config.skipSamples)
        let end = min(samples.count, start + config.windowSamples(for: stage))
        let silent = Analysis(
            profile: profile, config: config, levelDBFS: -200,
            scores: [Float](repeating: 0, count: profile.noteCount), pitchHz: nil, clarity: 0,
            stability: 1, attackRiseDB: nil)
        guard end - start >= Int(0.030 * config.sampleRate) else { return silent }
        let window = samples[start..<end]

        let rms = rmsAfterMean(window)
        let level = 20 * log10(max(rms, 1e-9))
        guard level >= config.minLevelDBFS else {
            return Analysis(
                profile: profile, config: config, levelDBFS: level, scores: silent.scores,
                pitchHz: nil, clarity: 0, stability: 1, attackRiseDB: nil)
        }

        let range = profile.frequencyRange
        let estimate = PitchEstimator.estimate(
            window, sampleRate: config.sampleRate, minHz: range.lowerBound * 0.95,
            maxHz: range.upperBound * 1.05)
        let stability = steadiness(of: window, range: range)
        let spectrum = fft.magnitudes(of: window)
        var scores = templateScores(spectrum: spectrum)

        if let est = estimate {
            let c = max(0, min(1, (est.clarity - 0.5) / 0.4))
            for i in scores.indices {
                let note = profile.lowestNote + i
                let d = octaveFoldedDistance(est.hz, Note.frequency(note))
                let prior = Float(exp(-Double(d * d) / (0.45 * 0.45)))
                scores[i] *= 1 - config.pitchPriorStrength * c * (1 - prior)
            }
        }
        return Analysis(
            profile: profile, config: config, levelDBFS: level, scores: scores,
            pitchHz: estimate?.hz, clarity: estimate?.clarity ?? 0, stability: stability,
            attackRiseDB: attackRise(samples: samples, onset: onset))
    }

    // MARK: Pieces

    private func attackRise(samples: [Float], onset: Int) -> Float? {
        let sr = config.sampleRate
        let preFrom = onset - Int(0.040 * sr), preTo = onset - Int(0.010 * sr)
        let postTo = onset + Int(0.020 * sr)
        guard preFrom >= 0, onset >= 0, postTo <= samples.count else { return nil }
        let pre = rmsAfterMean(samples[preFrom..<preTo])
        let post = rmsAfterMean(samples[onset..<postTo])
        return 20 * log10(max(post, 1e-6) / max(pre, 1e-6))
    }

    private func rmsAfterMean(_ x: ArraySlice<Float>) -> Float {
        var mean: Float = 0
        for s in x { mean += s }
        mean /= Float(x.count)
        var sum: Float = 0
        for s in x { sum += (s - mean) * (s - mean) }
        return (sum / Float(x.count)).squareRoot()
    }

    /// Distance in semitones between two pitches, ignoring octaves.
    private func octaveFoldedDistance(_ a: Float, _ b: Float) -> Float {
        let x = 12 * Float(log2(Double(a / b)))
        return abs(x - 12 * (x / 12).rounded())
    }

    /// A keyboard holds its pitch; speech slides. Compares the pitch of the first three quarters
    /// of the window with the last three quarters.
    private func steadiness(of window: ArraySlice<Float>, range: ClosedRange<Float>) -> Float {
        let n = window.count
        let part = n * 3 / 4
        let first = window.prefix(part)
        let last = window.suffix(part)
        let a = PitchEstimator.estimate(
            first, sampleRate: config.sampleRate, minHz: range.lowerBound * 0.95,
            maxHz: range.upperBound * 1.05)
        let b = PitchEstimator.estimate(
            last, sampleRate: config.sampleRate, minHz: range.lowerBound * 0.95,
            maxHz: range.upperBound * 1.05)
        guard let a, let b else { return (a == nil && b == nil) ? 0.5 : 0.7 }
        let d = octaveFoldedDistance(a.hz, b.hz)
        if d <= 0.4 { return 1 }
        return max(0.5, 1 - (d - 0.4) / 2)
    }

    /// For each key: how well its harmonic series explains the spectrum.
    ///
    /// score = sqrt(share of the band's energy that sits on the key's harmonics)
    ///         * coverage (how many of its harmonics are really there, weighted to the low ones)
    ///
    /// An octave too low explains the same energy but half of its harmonics are missing (low
    /// coverage); an octave too high has every harmonic present but explains only part of the
    /// energy. A missing or weak fundamental costs a key one harmonic of many, not the key.
    private func templateScores(spectrum: [Float]) -> [Float] {
        let binHz = config.sampleRate / Float(config.fftSize)
        let lo = max(1, Int(config.bandMinHz / binHz))
        let hi = min(spectrum.count - 2, Int(config.bandMaxHz / binHz))
        guard hi > lo else { return [Float](repeating: 0, count: profile.noteCount) }

        var total: Float = 0
        var strongest: Float = 0
        for k in lo...hi {
            total += spectrum[k] * spectrum[k]
            strongest = max(strongest, spectrum[k])
        }
        guard total > 1e-14, strongest > 0 else {
            return [Float](repeating: 0, count: profile.noteCount)
        }
        let floor = median(of: spectrum[lo...hi])
        let tolerance = Float(pow(2.0, Double(config.harmonicToleranceSemitones) / 12.0))

        return (profile.lowestNote...profile.highestNote).map { note in
            let f0 = Note.frequency(note)
            var explained: Float = 0
            var present: Float = 0
            var weights: Float = 0
            var h = 1
            while h <= config.maxHarmonics, Float(h) * f0 <= config.bandMaxHz {
                let centre = Float(h) * f0
                var kLo = Int((centre / tolerance) / binHz)
                var kHi = Int((centre * tolerance) / binHz) + 1
                if kHi - kLo < 4 {
                    let mid = (kLo + kHi) / 2
                    kLo = mid - 2
                    kHi = mid + 2
                }
                kLo = max(lo, kLo)
                kHi = min(hi, kHi)
                var peak: Float = 0
                var energy: Float = 0
                if kLo <= kHi {
                    for k in kLo...kHi {
                        peak = max(peak, spectrum[k])
                        energy += spectrum[k] * spectrum[k]
                    }
                }
                let relative = peak / strongest
                let snr = peak / max(floor, 1e-12)
                let strength =
                    min(1, max(0, (relative - 0.03) / 0.12)) * min(1, max(0, (snr - 3) / 3))
                let weight = 1 / Float(h).squareRoot()
                present += weight * strength
                weights += weight
                explained += energy
                h += 1
            }
            guard weights > 0 else { return 0 }
            let share = min(1, explained / total)
            return share.squareRoot() * (present / weights)
        }
    }

    private func median(of values: ArraySlice<Float>) -> Float {
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }
}
