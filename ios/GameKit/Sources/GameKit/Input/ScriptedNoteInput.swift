import Foundation

/// A note source driven by a test or a preview: it plays what it is told, and remembers what the
/// game expected.
public final class ScriptedNoteInput: NoteInput {
    public let events: AsyncStream<NoteEvent>
    private let continuation: AsyncStream<NoteEvent>.Continuation
    private let expectations = Locked<[[Int]]>([])
    private let clock = Locked<TimeInterval>(0)
    private let source: NoteSource

    /// `source` is what the events say they are, so a test can stand in for the microphone.
    public init(source: NoteSource = .touch) {
        (events, continuation) = AsyncStream.makeStream(of: NoteEvent.self, bufferingPolicy: .unbounded)
        self.source = source
    }

    deinit { continuation.finish() }

    /// Plays one note, a fixed 0.5 s after the last one.
    public func play(_ note: Int, confidence: Double = 1) {
        let time = clock.withLock { now -> TimeInterval in
            now += 0.5
            return now
        }
        continuation.yield(NoteEvent(note: note, time: time, confidence: confidence, source: source))
    }

    /// Plays several notes in order.
    public func play(_ notes: [Int]) {
        for note in notes { play(note) }
    }

    public func finish() { continuation.finish() }

    public func expect(_ notes: [Int]) {
        expectations.withLock { $0.append(notes) }
    }

    /// Every expectation the game has announced, oldest first.
    public var announcedExpectations: [[Int]] { expectations.withLock { $0 } }
}
