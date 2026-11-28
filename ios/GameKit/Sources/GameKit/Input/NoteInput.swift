import Foundation

/// Where the game gets its notes from: the on-screen keyboard, the microphone or MIDI.
///
/// Wait mode asks a closed question ("was the expected note played?"), which a listening source
/// can answer far more reliably than "which note was that?". So the game tells the input what it
/// expects next with `expect(_:)`. A source that cannot use the hint (touch, MIDI) ignores it.
public protocol NoteInput: Sendable {
    /// Every note played, in order. One consumer: iterate it from one place.
    var events: AsyncStream<NoteEvent> { get }

    /// The notes wait mode is waiting for now (several for a chord; empty when it is not waiting
    /// for anything). Called every time the expectation changes.
    func expect(_ notes: [Int])
}

/// A small lock for state a `Sendable` input shares between threads.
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

/// The monotonic clock the events use.
public enum NoteClock {
    public static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
}
