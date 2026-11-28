/// What the listener reports for one key press.
public struct ListenEvent: Sendable {
    public let stage: AnalysisStage
    /// Where the attack is, counted in samples from the start of the stream.
    public let onsetSample: Int
    /// How many samples had arrived when this answer was made.
    public let decidedAtSample: Int
    public let analysis: Analysis

    /// Time from the key press to the answer, in the audio's own time (no I/O or screen delay).
    public func audioLatencySeconds(sampleRate: Float) -> Float {
        Float(decidedAtSample - onsetSample) / sampleRate
    }
}

/// Live listening as a value: blocks of samples in, key presses out. The iPad app and the Mac
/// tool both run this, so what is measured on recordings is what runs live.
///
/// Each press is answered twice: a provisional answer about 60 ms after the key press (for the
/// first reaction on screen) and a final one about 150 ms after (for scoring).
public struct StreamingListener: Sendable {
    public let analyzer: NoteAnalyzer
    private var onsets: OnsetDetector
    private var samples: [Float] = []
    private var samplesStart = 0
    private var total = 0
    private var waiting: [(onset: Int, provisionalDone: Bool)] = []

    public init(profile: KeyboardProfile, config: AnalysisConfig = AnalysisConfig()) {
        analyzer = NoteAnalyzer(profile: profile, config: config)
        var onsetConfig = OnsetConfig()
        onsetConfig.sampleRate = config.sampleRate
        onsets = OnsetDetector(config: onsetConfig)
    }

    /// Onsets seen so far are reported as soon as they are found, by an event with
    /// `stage == .provisional`.
    public mutating func push(_ block: [Float]) -> [ListenEvent] {
        samples.append(contentsOf: block)
        total += block.count
        for onset in onsets.push(block) { waiting.append((onset.sample, false)) }

        var events: [ListenEvent] = []
        var remaining: [(onset: Int, provisionalDone: Bool)] = []
        for var w in waiting {
            if !w.provisionalDone, total - w.onset >= analyzer.samplesNeeded(stage: .provisional) {
                events.append(makeEvent(onset: w.onset, stage: .provisional))
                w.provisionalDone = true
            }
            if total - w.onset >= analyzer.samplesNeeded(stage: .final) {
                events.append(makeEvent(onset: w.onset, stage: .final))
            } else {
                remaining.append(w)
            }
        }
        waiting = remaining
        trim()
        return events
    }

    /// Everything in a buffer, in blocks of `blockSize` as a live tap would deliver, followed by
    /// enough silence for the last press to be answered.
    public static func run(
        profile: KeyboardProfile, config: AnalysisConfig = AnalysisConfig(), samples: [Float],
        blockSize: Int = 256
    ) -> [ListenEvent] {
        var listener = StreamingListener(profile: profile, config: config)
        var events: [ListenEvent] = []
        var i = 0
        while i < samples.count {
            events += listener.push(Array(samples[i..<min(samples.count, i + blockSize)]))
            i += blockSize
        }
        let tail = Int(0.3 * config.sampleRate)
        events += listener.push([Float](repeating: 0, count: tail))
        return events
    }

    private mutating func makeEvent(onset: Int, stage: AnalysisStage) -> ListenEvent {
        let local = onset - samplesStart
        let analysis = analyzer.analyze(samples: samples, onset: local, stage: stage)
        return ListenEvent(
            stage: stage, onsetSample: onset, decidedAtSample: total, analysis: analysis)
    }

    private mutating func trim() {
        let keep = 48_000
        let oldestNeeded = waiting.map(\.onset).min() ?? (total - 4_096)
        let drop = min(samples.count - keep, oldestNeeded - 2_048 - samplesStart)
        if drop > keep {
            samples.removeFirst(drop)
            samplesStart += drop
        }
    }
}
