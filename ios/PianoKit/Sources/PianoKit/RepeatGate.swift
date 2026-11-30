/// One key press must not satisfy two notes in a row that are the same key. A key that rings on
/// can be heard again as a second attack by a detector (a decaying note with a bump in it), and
/// the game, waiting for the same key again, would take it for the next note.
///
/// So when the key the game is waiting for is the key just passed on, its onset must be a real
/// new press: either well apart from the last one, or close but with a clear rise in level (a
/// fresh strike on a note that is still sounding rises less than one out of silence).
public struct RepeatGate: Sendable, Equatable {
    /// Apart by at least this long, any onset is a new press.
    public var minGapSeconds: Double
    /// Closer than that, but at least this far apart ...
    public var minFreshGapSeconds: Double
    /// ... it must also rise at least this many dB at the attack (`Analysis.attackRiseDB`).
    public var minFreshRiseDB: Float

    public init(minGapSeconds: Double = 0.4, minFreshGapSeconds: Double = 0.12, minFreshRiseDB: Float = 8) {
        self.minGapSeconds = minGapSeconds
        self.minFreshGapSeconds = minFreshGapSeconds
        self.minFreshRiseDB = minFreshRiseDB
    }

    public static let standard = RepeatGate()

    /// Whether an onset `gap` seconds after the last pass of the same key is a new press.
    public func allows(gapSeconds gap: Double, attackRiseDB rise: Float?) -> Bool {
        if gap >= minGapSeconds { return true }
        guard gap >= minFreshGapSeconds, let rise else { return false }
        return rise >= minFreshRiseDB
    }
}
