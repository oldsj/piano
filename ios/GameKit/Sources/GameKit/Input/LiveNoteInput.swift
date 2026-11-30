import Foundation

/// Whether a live input is hearing the player right now.
public enum ListeningStatus: Sendable, Equatable {
    case listening
    /// Interrupted (a call, Siri, the app in the background, a route change) and trying to come back.
    case paused
    /// Not listening, and why, in words a parent can use. The screen offers a retry.
    case notListening(String)
}

/// A note source that has to be switched on and off, such as the microphone. The game starts it
/// when a song opens and ends it when the song closes.
public protocol LiveNoteInput: NoteInput {
    /// Starts listening. Returns nil when it is, or a sentence saying why not (shown to the
    /// player; the on-screen keys keep working either way).
    @MainActor func begin() async -> String?
    @MainActor func end()
    /// The status now and whenever it changes. Each call gives its own stream.
    func statusUpdates() -> AsyncStream<ListeningStatus>
    /// Tries to listen again (the retry on screen). Returns nil when it works, else why not.
    @MainActor func retry() async -> String?
}

/// Several inputs as one: whichever has a note, the game hears it. The on-screen keyboard and the
/// microphone together, for example.
public final class CombinedNoteInput: NoteInput {
    public let events: AsyncStream<NoteEvent>
    private let continuation: AsyncStream<NoteEvent>.Continuation
    private let inputs: [any NoteInput]
    private let pumps = Locked<[Task<Void, Never>]>([])

    public init(_ inputs: [any NoteInput]) {
        self.inputs = inputs
        (events, continuation) = AsyncStream.makeStream(of: NoteEvent.self, bufferingPolicy: .unbounded)
        let continuation = continuation
        let tasks = inputs.map { input in
            Task {
                for await event in input.events { continuation.yield(event) }
            }
        }
        pumps.withLock { $0 = tasks }
    }

    deinit {
        pumps.withLock { $0.forEach { $0.cancel() } }
        continuation.finish()
    }

    public func expect(_ notes: [Int]) {
        for input in inputs { input.expect(notes) }
    }

    /// Ends the stream and stops listening to the inputs.
    public func finish() {
        pumps.withLock { $0.forEach { $0.cancel() } }
        continuation.finish()
    }
}
