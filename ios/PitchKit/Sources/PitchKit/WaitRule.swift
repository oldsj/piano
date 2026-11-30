/// What the game does with one answer from the detector in wait mode. One function, used by the
/// app (through PianoKit) and by `pitch-eval`, so the numbers the evaluation prints are what a
/// child would meet.
///
/// - A key the detector **accepts** is accepted, whatever its confidence: it already passed the
///   detector's own threshold (`AnalysisConfig.minScore`, `acceptRatio`), and a second, higher bar
///   in the game would throw away right notes the detector said it heard.
/// - A key heard **instead** counts as a miss only when it is plainly a key struck: a confident
///   answer, and a sharp attack (`Analysis.attackRiseDB`). A cough, a clap or a voice has a slow
///   rise or a vague pitch; blaming a child for noise is worse than missing a real wrong key,
///   which the song will simply go on waiting through.
public struct WaitRule: Sendable, Equatable {
    public enum Decision: Sendable, Equatable {
        /// One of the expected keys was heard.
        case accepted(note: Int, confidence: Float)
        /// Another key was struck: a miss.
        case wrong(heard: Int, confidence: Float)
        case ignored(Reason)
    }

    public enum Reason: Sendable, Equatable {
        case nothingHeard
        /// A different key, but not confident enough to say so.
        case unsureWhichKey
        /// A different key, but the sound did not start like a key being struck.
        case softAttack
    }

    /// A wrong key must be heard at least this confidently to count.
    public var minWrongConfidence: Float
    /// ... and its level must rise by at least this many dB at the attack. A key struck in a
    /// quiet room rises 20 dB or more; speech and sustained sounds rise slowly. First guess, to be
    /// tuned on recordings.
    public var minWrongAttackRiseDB: Float

    public init(minWrongConfidence: Float = 0.5, minWrongAttackRiseDB: Float = 14) {
        self.minWrongConfidence = minWrongConfidence
        self.minWrongAttackRiseDB = minWrongAttackRiseDB
    }

    public static let standard = WaitRule()

    /// The decisions for one settled answer while the game waits for `expected` (never empty).
    /// Every expected key that was heard is `.accepted`; otherwise there is exactly one other
    /// decision.
    public func decide(_ analysis: Analysis, expected: [Int]) -> [Decision] {
        var accepted: [Decision] = []
        for note in expected {
            let result = analysis.expected(note)
            if result.verdict == .accepted { accepted.append(.accepted(note: note, confidence: result.confidence)) }
        }
        if !accepted.isEmpty { return accepted }
        guard let first = expected.first else { return [.ignored(.nothingHeard)] }
        let result = analysis.expected(first)
        guard case .wrongNote(let heard) = result.verdict else { return [.ignored(.nothingHeard)] }
        guard result.confidence >= minWrongConfidence else { return [.ignored(.unsureWhichKey)] }
        // No measured attack (the press came too soon after the start) is not a sharp one.
        guard let rise = analysis.attackRiseDB, rise >= minWrongAttackRiseDB else {
            return [.ignored(.softAttack)]
        }
        return [.wrong(heard: heard, confidence: result.confidence)]
    }
}
