import Foundation
import GameKit
import PitchKit

/// The microphone as a game input: a `ListenSource` through `ListenAdapter`, told by wait mode
/// which keys to expect. Audio never leaves the iPad: this only produces note numbers.
public final class MicrophoneNoteInput: LiveNoteInput, @unchecked Sendable {
    public let events: AsyncStream<NoteEvent>
    private let continuation: AsyncStream<NoteEvent>.Continuation
    private let source: any ListenSource

    private enum Phase { case idle, starting, running }

    private struct State {
        var expected: [Int] = []
        var adapter = ListenAdapter()
        var observer: UUID?
        var stateObserver: UUID?
        var phase = Phase.idle
        /// Bumped by every `begin()` and `end()`: a `begin()` that finds it changed has been ended.
        var generation = 0
        var statusContinuations: [UUID: AsyncStream<ListeningStatus>.Continuation] = [:]
        var status: ListeningStatus?
    }
    private let state = Locked(State())

    public init(source: any ListenSource, adapter: ListenAdapter = ListenAdapter()) {
        self.source = source
        (events, continuation) = AsyncStream.makeStream(of: NoteEvent.self, bufferingPolicy: .unbounded)
        state.withLock { $0.adapter = adapter }
    }

    deinit { continuation.finish() }

    public func expect(_ notes: [Int]) {
        state.withLock { $0.expected = notes }
    }

    public func statusUpdates() -> AsyncStream<ListeningStatus> {
        let (stream, continuation) = AsyncStream.makeStream(of: ListeningStatus.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        let current = state.withLock { s -> ListeningStatus? in
            s.statusContinuations[id] = continuation
            return s.status
        }
        if let current { continuation.yield(current) }
        continuation.onTermination = { [state] _ in state.withLock { _ = $0.statusContinuations.removeValue(forKey: id) } }
        return stream
    }

    private func publish(_ status: ListeningStatus) {
        let all = state.withLock { s -> [AsyncStream<ListeningStatus>.Continuation] in
            s.status = status
            return Array(s.statusContinuations.values)
        }
        for c in all { c.yield(status) }
    }

    /// Starts listening. Returns nil when it is, else why not. If the song was left (`end()`)
    /// while this was still waiting for the permission prompt or the engine, the microphone is
    /// not left on: `end()` has already released its hold.
    @MainActor
    public func begin() async -> String? {
        let ticket = state.withLock { s -> Int? in
            guard s.phase == .idle else { return nil }
            s.phase = .starting
            s.generation += 1
            return s.generation
        }
        guard let ticket else { return nil }
        do {
            _ = try await source.start()
        } catch InputError.cancelled {
            return nil
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? "Listening could not start."
            let stillMine = state.withLock { s -> Bool in
                guard s.generation == ticket else { return false }
                s.phase = .idle
                return true
            }
            if stillMine { publish(.notListening(message)) }
            return message
        }
        let observer = source.observe(onEvent: { [weak self] live in self?.receive(live) }, onLevel: nil)
        let stateObserver = source.observeState { [weak self] s in self?.sourceStateChanged(s) }
        let adopted = state.withLock { s -> Bool in
            guard s.generation == ticket, s.phase == .starting else { return false }
            s.phase = .running
            s.observer = observer
            s.stateObserver = stateObserver
            return true
        }
        guard adopted else {
            // `end()` came while we waited, and has already released this start's hold.
            source.stopObserving(observer)
            source.stopObserving(stateObserver)
            return nil
        }
        return nil
    }

    @MainActor
    public func end() {
        let (wasStarted, observers) = state.withLock { s -> (Bool, [UUID]) in
            let wasStarted = s.phase != .idle
            s.phase = .idle
            s.generation += 1
            let observers = [s.observer, s.stateObserver].compactMap { $0 }
            s.observer = nil
            s.stateObserver = nil
            return (wasStarted, observers)
        }
        for id in observers { source.stopObserving(id) }
        // One `begin()` took one hold on the microphone, and this gives it back (also when the
        // start has not finished: the session then never turns the engine on).
        if wasStarted { source.stop() }
    }

    @MainActor
    public func retry() async -> String? {
        let message = await source.restart()
        if let message { publish(.notListening(message)) }
        return message
    }

    private func sourceStateChanged(_ s: ListeningState) {
        switch s {
        case .listening: publish(.listening)
        case .paused: publish(.paused)
        case .failed(let message): publish(.notListening(message))
        }
    }

    /// Called on the audio queue for every answer.
    func receive(_ live: LiveEvent) {
        let heard = state.withLock { s in s.adapter.notes(for: live.event, expected: s.expected) }
        for h in heard {
            continuation.yield(
                NoteEvent(
                    note: h.note, time: live.onsetHostSeconds, confidence: Double(h.confidence),
                    source: .microphone, vetted: h.vetted))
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
