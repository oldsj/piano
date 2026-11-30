import Foundation
import PitchKit

/// What the audio hardware gave us, for the screen.
public struct InputInfo: Sendable, Equatable {
    public var sampleRate: Double
    public var ioBufferMs: Double
    public var inputLatencyMs: Double
    /// The block size asked for. What the hardware really delivers is `LiveEvent.blockFrames`.
    public var requestedFrames: Int
    public var route: String
    /// How the samples reach the detector: "tap" or "sink node".
    public var path: String

    public init(
        sampleRate: Double, ioBufferMs: Double, inputLatencyMs: Double, requestedFrames: Int,
        route: String, path: String
    ) {
        self.sampleRate = sampleRate
        self.ioBufferMs = ioBufferMs
        self.inputLatencyMs = inputLatencyMs
        self.requestedFrames = requestedFrames
        self.route = route
        self.path = path
    }
}

/// A key press the listener has an answer for, with the host-clock times needed to measure how
/// long it took to get here.
public struct LiveEvent: Sendable {
    public let event: ListenEvent
    /// The same press analysed over a wide range of keys (see `MicrophoneSession.setWideSearch`):
    /// the "unfolded" pitch, for finding out which octave a key really is. Nil unless asked for.
    public let wide: Analysis?
    /// When the attack reached the microphone, in the host clock's seconds (the same clock as
    /// `CACurrentMediaTime` and `ProcessInfo.systemUptime`).
    public let onsetHostSeconds: Double
    /// When the listener had the answer.
    public let producedHostSeconds: Double
    /// How many frames the block that completed this answer had: what the hardware really
    /// delivers, whatever was asked for.
    public let blockFrames: Int

    public init(
        event: ListenEvent, wide: Analysis? = nil, onsetHostSeconds: Double, producedHostSeconds: Double,
        blockFrames: Int = 0
    ) {
        self.event = event
        self.wide = wide
        self.onsetHostSeconds = onsetHostSeconds
        self.producedHostSeconds = producedHostSeconds
        self.blockFrames = blockFrames
    }
}

public enum InputError: Error, LocalizedError, Equatable {
    case micDenied
    case wrongSampleRate(Double)
    case unavailable(String)
    case engine(String)
    /// Everyone who asked to listen gave up before it started. Not a failure to report.
    case cancelled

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
        case .cancelled:
            return "Listening was switched off before it started."
        }
    }
}

/// Whether the microphone is hearing right now.
public enum ListeningState: Sendable, Equatable {
    case listening
    /// Interrupted (a call, Siri, the app in the background, the route changing).
    case paused
    case failed(String)
}

/// Something that hears the keyboard and reports key presses: the microphone in the app, a fake
/// in tests. Starts and stops are counted, so the game and the parent area can each ask for it.
public protocol ListenSource: AnyObject, Sendable {
    /// Calls back on a background queue for every answer (and for the input level).
    func observe(
        onEvent: @escaping @Sendable (LiveEvent) -> Void, onLevel: (@Sendable (Float) -> Void)?
    ) -> UUID
    /// Calls back whenever the listening state changes.
    func observeState(_ onState: @escaping @Sendable (ListeningState) -> Void) -> UUID
    func stopObserving(_ id: UUID)
    var state: ListeningState { get }
    /// Starts, or joins what is running. Each call that returns needs a `stop()`.
    @MainActor func start() async throws -> InputInfo
    @MainActor func stop()
    /// Tries again after an interruption or a failure. Nil when it works, else why not.
    @MainActor func restart() async -> String?
}
