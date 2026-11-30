import Foundation
import GameKit
import PitchKit

/// The microphone as a game input: a `ListenSource` through `ListenAdapter`, told by wait mode
/// which keys to expect. Audio never leaves the iPad: this only produces note numbers.
public final class MicrophoneNoteInput: LiveNoteInput, @unchecked Sendable {
    public let events: AsyncStream<NoteEvent>
    private let continuation: AsyncStream<NoteEvent>.Continuation
    private let source: any ListenSource

    private struct State {
        var expected: [Int] = []
        var adapter = ListenAdapter()
        var observer: UUID?
    }
    private let state = Locked(State())

    public init(source: any ListenSource) {
        self.source = source
        (events, continuation) = AsyncStream.makeStream(of: NoteEvent.self, bufferingPolicy: .unbounded)
    }

    deinit { continuation.finish() }

    public func expect(_ notes: [Int]) {
        state.withLock { $0.expected = notes }
    }

    @MainActor
    public func begin() async -> String? {
        do {
            _ = try await source.start()
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? "Listening could not start."
        }
        let id = source.observe(onEvent: { [weak self] live in self?.receive(live) }, onLevel: nil)
        let old = state.withLock { s -> UUID? in
            let old = s.observer
            s.observer = id
            return old
        }
        if let old { source.stopObserving(old) }
        return nil
    }

    @MainActor
    public func end() {
        let id = state.withLock { s -> UUID? in
            let id = s.observer
            s.observer = nil
            return id
        }
        guard let id else { return }
        source.stopObserving(id)
        source.stop()
    }

    /// Called on the audio queue for every answer.
    func receive(_ live: LiveEvent) {
        let notes = state.withLock { s in s.adapter.notes(for: live.event, expected: s.expected) }
        for n in notes {
            continuation.yield(
                NoteEvent(note: n.note, time: live.onsetHostSeconds, confidence: Double(n.confidence), source: .microphone))
        }
    }
}

/// A small lock around a value.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
