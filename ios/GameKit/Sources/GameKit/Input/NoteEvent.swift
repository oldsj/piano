import Foundation

/// Where a note event came from.
public enum NoteSource: String, Sendable, Codable, CaseIterable {
    /// The on-screen keyboard.
    case touch
    /// The microphone, through the pitch detector.
    case microphone
    /// A MIDI keyboard.
    case midi
}

/// One note the player played.
public struct NoteEvent: Sendable, Equatable {
    /// MIDI note number. 60 is middle C (C4).
    public var note: Int
    /// Seconds on a monotonic clock (`ProcessInfo.systemUptime`), when the note began.
    public var time: TimeInterval
    /// 0...1. How sure the source is. Touch and MIDI are always 1.
    public var confidence: Double
    public var source: NoteSource
    /// The source has already decided this is a real note and applied its own threshold (the
    /// detector's "accepted" verdict, a miss it was sure of), so the game's own gate on
    /// `confidence` does not apply. Without it, a note is believed from `minConfidence` up.
    public var vetted: Bool

    public init(note: Int, time: TimeInterval, confidence: Double = 1, source: NoteSource, vetted: Bool = false) {
        self.note = note
        self.time = time
        self.confidence = confidence
        self.source = source
        self.vetted = vetted
    }
}
