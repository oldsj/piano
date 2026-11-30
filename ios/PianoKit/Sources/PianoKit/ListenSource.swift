import Foundation
import PitchKit

/// What the audio hardware gave us, for the screen.
public struct InputInfo: Sendable, Equatable {
    public var sampleRate: Double
    public var ioBufferMs: Double
    public var inputLatencyMs: Double
    public var tapFrames: Int
    public var route: String
}

/// A key press the listener has an answer for, with the host-clock times needed to measure how
/// long it took to get here.
public struct LiveEvent: Sendable {
    public let event: ListenEvent
    /// When the attack reached the microphone, in the host clock's seconds (the same clock as
    /// `CACurrentMediaTime` and `ProcessInfo.systemUptime`).
    public let onsetHostSeconds: Double
    /// When the listener had the answer.
    public let producedHostSeconds: Double

    public init(event: ListenEvent, onsetHostSeconds: Double, producedHostSeconds: Double) {
        self.event = event
        self.onsetHostSeconds = onsetHostSeconds
        self.producedHostSeconds = producedHostSeconds
    }
}

public enum InputError: Error, LocalizedError {
    case micDenied
    case wrongSampleRate(Double)
    case unavailable(String)
    case engine(String)

    public var errorDescription: String? {
        switch self {
        case .micDenied:
            return "Microphone access is off. Turn it on for Piano in Settings > Privacy & Security > Microphone."
        case .wrongSampleRate(let rate):
            return "The microphone runs at \(Int(rate)) Hz here. Piano needs 48 000 Hz. Unplug any headset or USB microphone and try again."
        case .unavailable(let why):
            return why
        case .engine(let message):
            return "The audio engine would not start: \(message)"
        }
    }
}

/// Something that hears the keyboard and reports key presses: the microphone in the app, a fake
/// in tests. Starts and stops are counted, so the game and the parent area can each ask for it.
public protocol ListenSource: AnyObject, Sendable {
    /// Calls back on a background queue for every answer (and for the input level).
    func observe(
        onEvent: @escaping @Sendable (LiveEvent) -> Void, onLevel: (@Sendable (Float) -> Void)?
    ) -> UUID
    func stopObserving(_ id: UUID)
    @MainActor func start() async throws -> InputInfo
    @MainActor func stop()
}
