#if canImport(UIKit)
import UIKit
#endif
import Foundation

/// Keeps the screen on while a song is open: a child sitting at a keyboard does not touch the
/// glass for a minute at a time, and the iPad would dim and lock in the middle of a song.
/// Counted, so overlapping holds cannot release each other's.
@MainActor
public final class ScreenWake {
    private let apply: (Bool) -> Void
    public private(set) var holders = 0

    public init(apply: @escaping (Bool) -> Void) { self.apply = apply }

    /// The app's own: the idle timer of the iPad.
    public static let shared = ScreenWake { on in
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = on
        #endif
    }

    public func hold() {
        holders += 1
        if holders == 1 { apply(true) }
    }

    public func release() {
        guard holders > 0 else { return }
        holders -= 1
        if holders == 0 { apply(false) }
    }
}
