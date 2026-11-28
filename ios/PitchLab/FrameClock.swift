import QuartzCore
import UIKit

/// Calls back once with the time the next frame will reach the screen, so a press-to-screen
/// delay can be measured against the clock the audio timestamps use.
@MainActor
final class FrameClock: NSObject {
    private var link: CADisplayLink?
    private var waiting: [@MainActor (CFTimeInterval) -> Void] = []

    func nextFrame(_ body: @escaping @MainActor (CFTimeInterval) -> Void) {
        waiting.append(body)
        guard link == nil else { return }
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func tick(_ link: CADisplayLink) {
        let time = link.targetTimestamp
        let bodies = waiting
        waiting = []
        link.invalidate()
        self.link = nil
        for body in bodies { body(time) }
    }
}
