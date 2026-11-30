import Foundation

/// A system event that may have stopped the engine.
public enum MicSystemEvent: Sendable, Equatable {
    case interruptionBegan
    case interruptionEnded
    case routeChanged
    case configurationChanged
    case mediaServicesReset
}

/// The part of the microphone that touches the operating system: permission, the audio session,
/// the engine. The session logic above it (counting users, one start in flight, restarting after
/// an interruption) does not, so it can be tested with a fake.
public protocol MicBackend: AnyObject, Sendable {
    func requestPermission() async -> Bool
    /// Configures the audio session and engine and starts delivering blocks of 48 kHz mono samples
    /// with the host time (mach ticks) of each block's first sample. Delivery is on the backend's
    /// own thread. Called again to restart, after `stop()`.
    @MainActor func start(
        sink: @escaping @Sendable (_ block: [Float], _ hostTime: UInt64) -> Void,
        onSystemEvent: @escaping @Sendable (MicSystemEvent) -> Void
    ) throws -> InputInfo
    @MainActor func stop()
}
