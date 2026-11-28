import Foundation

/// The on-screen keyboard as a note source: the keyboard view calls `press(_:)` for each touch.
public final class TouchNoteInput: NoteInput {
    public let events: AsyncStream<NoteEvent>
    private let continuation: AsyncStream<NoteEvent>.Continuation
    private let clock: @Sendable () -> TimeInterval

    public init(clock: @escaping @Sendable () -> TimeInterval = NoteClock.now) {
        (events, continuation) = AsyncStream.makeStream(of: NoteEvent.self, bufferingPolicy: .unbounded)
        self.clock = clock
    }

    deinit { continuation.finish() }

    /// A key went down.
    public func press(_ note: Int) {
        continuation.yield(NoteEvent(note: note, time: clock(), confidence: 1, source: .touch))
    }

    /// Touch is open-set already: it ignores the expectation.
    public func expect(_ notes: [Int]) {}

    /// Ends the stream.
    public func finish() { continuation.finish() }
}
