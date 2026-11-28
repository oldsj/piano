import Foundation

/// Where the falling notes are, as a beat number, eased towards the beat wait mode is waiting
/// for. Pure arithmetic, so it can be tested without a screen.
///
/// The notes fall at the song's own speed, or faster to catch up when the player has moved on
/// quickly, and stop exactly when the next note is on the keys. They never overshoot.
public struct LanePlayhead: Sendable, Equatable {
    public private(set) var position: Double
    private var lastTime: TimeInterval?

    /// Catch-up rate: beats per second per beat of distance.
    static let catchUp = 5.0

    public init(position: Double = 0) { self.position = position }

    /// Moves to `time` (seconds, any monotonic clock) and returns the new position.
    @discardableResult
    public mutating func advance(to time: TimeInterval, target: Double, beatsPerSecond: Double) -> Double {
        defer { lastTime = time }
        // The first frame starts where the song is, however far in.
        guard let last = lastTime else {
            position = target
            return position
        }
        let dt = min(max(time - last, 0), 0.25)
        let gap = target - position
        if gap > 0 {
            let speed = max(beatsPerSecond, gap * Self.catchUp)
            position += min(gap, speed * dt)
        } else if gap < 0 {
            // Going back (a restart): jump, there is nothing to watch.
            position = target
        }
        return position
    }
}
