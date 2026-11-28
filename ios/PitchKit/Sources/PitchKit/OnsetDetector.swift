#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A key press found in the sample stream.
public struct Onset: Sendable, Equatable {
    /// Index of the first sample of the attack, counted from the start of the stream.
    public let sample: Int
    /// Spectral flux at the peak. Only comparable within one stream.
    public let strength: Float

    public init(sample: Int, strength: Float) {
        self.sample = sample
        self.strength = strength
    }
}

public struct OnsetConfig: Sendable, Equatable {
    public var sampleRate: Float = 48_000
    public var frameSize = 1024
    public var hop = 256
    public var minHz: Float = 70
    public var maxHz: Float = 5000
    /// Magnitudes are compressed with log(1 + compression * magnitude) before the difference.
    public var compression: Float = 10_000
    /// Only a bin that rises by more than this (in log units, about 9 dB) counts towards the flux:
    /// the ordinary flicker of a noisy spectrum does not.
    public var rise: Float = 0.5
    /// Frames to see before any onset can be reported (the first frames have nothing to compare to).
    public var warmUpFrames = 14
    /// Each bin is compared with its median over this many frames, ending `referenceGap` frames
    /// before the current one. A median is steadier than the previous frame in a noisy room.
    public var referenceFrames = 12
    public var referenceGap = 2
    /// A peak must beat `thresholdScale` times the median of the recent flux...
    public var thresholdScale: Float = 1.8
    /// ...plus this much, in flux units.
    public var thresholdOffset: Float = 6
    /// Frames of flux history for the median (about 0.4 s).
    public var historyFrames = 80
    /// Nothing quieter than this (peak of the frame, linear) counts as a press.
    public var minFramePeak: Float = 0.002
    /// No second onset within this long.
    public var refractorySeconds: Float = 0.08

    public init() {}
}

/// Finds key presses with a log-compressed spectral flux and an adaptive threshold.
///
/// A value type: feed it blocks of any size with `push`. Decisions run one frame behind, so an
/// onset is reported about 10 ms after the attack, with the attack's own sample index.
public struct OnsetDetector: Sendable {
    public let config: OnsetConfig
    private let fft: FFT
    private let window: [Float]
    private let loBin: Int
    private let hiBin: Int

    private var history: [Float] = []        // recent samples, for frames and refinement
    private var historyStart = 0             // absolute index of history[0]
    private var total = 0                    // samples pushed so far
    private var nextFrameStart = 0           // absolute start of the next frame to analyse
    private var logFrames: [[Float]] = []   // recent log spectra, newest last
    private var above = false
    private var fluxHistory: [Float] = []
    private var lastOnsetSample = Int.min / 2

    public init(config: OnsetConfig = OnsetConfig()) {
        self.config = config
        fft = FFT(size: config.frameSize)
        window = (0..<config.frameSize).map {
            0.5 - 0.5 * Float(cos(2.0 * Double.pi * Double($0) / Double(config.frameSize - 1)))
        }
        let binHz = config.sampleRate / Float(config.frameSize)
        loBin = max(1, Int(config.minHz / binHz))
        hiBin = min(config.frameSize / 2, Int(config.maxHz / binHz))
    }

    /// Onsets whose attack lies in the stream so far, found as of this block.
    public mutating func push(_ block: [Float]) -> [Onset] {
        history.append(contentsOf: block)
        total += block.count
        var found: [Onset] = []
        while nextFrameStart + config.frameSize <= total {
            if let onset = processFrame(start: nextFrameStart) { found.append(onset) }
            nextFrameStart += config.hop
        }
        let keep = 16_384
        if history.count > keep * 2 {
            let drop = history.count - keep
            history.removeFirst(drop)
            historyStart += drop
        }
        return found
    }

    /// All onsets in a whole buffer.
    public static func detect(in samples: [Float], config: OnsetConfig = OnsetConfig()) -> [Onset] {
        var detector = OnsetDetector(config: config)
        var onsets = detector.push(samples)
        onsets += detector.push([Float](repeating: 0, count: config.frameSize * 2))
        return onsets
    }

    // MARK: -

    private mutating func processFrame(start: Int) -> Onset? {
        let n = config.frameSize
        let offset = start - historyStart
        var re = [Float](repeating: 0, count: n)
        var im = [Float](repeating: 0, count: n)
        var peak: Float = 0
        for i in 0..<n {
            let s = history[offset + i]
            peak = max(peak, abs(s))
            re[i] = s * window[i]
        }
        fft.forward(real: &re, imag: &im)
        let scale = 4 / Float(n)
        var logs = [Float](repeating: 0, count: hiBin + 1)
        for k in loBin...hiBin {
            let mag = (re[k] * re[k] + im[k] * im[k]).squareRoot() * scale
            logs[k] = Float(log(1 + Double(config.compression * mag)))
        }

        // Flux against the median of each bin over the recent past (not counting the last frames).
        var flux: Float = 0
        let usable = logFrames.count - config.referenceGap
        if usable >= config.referenceFrames / 2 {
            let from = max(0, usable - config.referenceFrames)
            let reference = logFrames[from..<usable]
            var column = [Float](repeating: 0, count: reference.count)
            for k in loBin...hiBin {
                for (i, f) in reference.enumerated() { column[i] = f[k] }
                column.sort()
                flux += max(0, logs[k] - column[column.count / 2] - config.rise)
            }
        }
        logFrames.append(logs)
        if logFrames.count > config.referenceFrames + config.referenceGap {
            logFrames.removeFirst()
        }

        let threshold = adaptiveThreshold()
        let warm = fluxHistory.count >= config.warmUpFrames
        fluxHistory.append(flux)
        if fluxHistory.count > config.historyFrames { fluxHistory.removeFirst() }

        // The rising edge: the first frame over the threshold.
        var result: Onset?
        if flux > threshold {
            if !above, warm, peak >= config.minFramePeak {
                let refined = refine(frameStart: start)
                let gap = Int(config.refractorySeconds * config.sampleRate)
                if refined - lastOnsetSample >= gap {
                    lastOnsetSample = refined
                    result = Onset(sample: refined, strength: flux)
                }
            }
            above = true
        } else {
            above = false
        }
        return result
    }

    private func adaptiveThreshold() -> Float {
        guard !fluxHistory.isEmpty else { return config.thresholdOffset }
        let sorted = fluxHistory.sorted()
        let median = sorted[sorted.count / 2]
        return config.thresholdScale * median + config.thresholdOffset
    }

    /// Finds the attack inside the frame: the first short block whose level rises sharply.
    private func refine(frameStart: Int) -> Int {
        let block = 96
        let from = max(historyStart, frameStart - 1024)
        let to = min(total, frameStart + config.frameSize + config.hop)
        guard to - from >= block * 4 else { return frameStart }
        var levels: [Float] = []
        var i = from
        while i + block <= to {
            var sum: Float = 0
            for j in 0..<block {
                let s = history[i - historyStart + j]
                sum += s * s
            }
            levels.append((sum / Float(block)).squareRoot())
            i += block
        }
        // The biggest rise is the attack; walk back to where the same rise began.
        var rises = [Float](repeating: 0, count: levels.count - 1)
        for b in rises.indices { rises[b] = levels[b + 1] - levels[b] }
        guard let top = rises.indices.max(by: { rises[$0] < rises[$1] }), rises[top] > 0 else {
            return frameStart
        }
        var b = top
        while b > 0, rises[b - 1] >= 0.4 * rises[top] { b -= 1 }
        return from + b * block + block / 2
    }
}
